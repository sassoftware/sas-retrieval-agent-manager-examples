#!/usr/bin/env bash
# Expose a SAS Retrieval Agent Manager (RAM) agent as a public Agent-to-Agent
# (A2A) endpoint. This script uses only kubectl, jq, and curl. It does not
# require the RAM UI extension.
#
# The script routes <base-path>/a2a/<agent-id> to the production A2A Service of
# the agent (TCP port 8001) and rewrites the path prefix to "/".
#
# Two routing modes are available:
#   httpproxy  Add a route to a RAM Contour HTTPProxy. The script finds the
#              HTTPProxy, the base path, and the host name in the namespace.
#   ingress    Create one NGINX Ingress for each agent.
#
# Run "expose-a2a.sh --help" for the commands and options.
set -euo pipefail

NAMESPACE="${A2A_NAMESPACE:-retagentmgr}"
MODE="${A2A_MODE:-auto}"
HTTPPROXY_NAME="${A2A_HTTPPROXY_NAME:-}"
BASE_PATH="${A2A_BASE_PATH:-}"
HOST="${A2A_HOST:-}"
SCHEME="${A2A_SCHEME:-https}"
INGRESS_CLASS="${A2A_INGRESS_CLASS:-}"
TLS_SECRET="${A2A_TLS_SECRET:-}"
TIMEOUT="${A2A_WAIT_TIMEOUT:-120}"
DRY_RUN=false
CHANGE_SENT=false
WAIT=false
INSECURE=false

# These values match the RAM agent deployment and the RAM UI extension.
A2A_PORT=8001
AGENT_LABEL="sas-retagentmgr/agent-id"
WORKLOAD_LABEL="sas-retagentmgr/workload-type"
MANAGED_LABEL="ram-extension/a2a-endpoint"
RESOURCE_PREFIX="retrieval-agent-manager-a2a-"

usage() {
  cat <<EOF
Usage: $(basename "$0") <command> [agent-id] [options]

Commands:
  agents             List agents that have a ready production A2A Service.
  list               List exposed A2A endpoints.
  expose <agent-id>  Expose the agent as an A2A endpoint.
  delete <agent-id>  Remove the A2A endpoint. The agent continues to run.
  wait <agent-id>    Wait for the endpoint, then show its agent card.

Options:
  -n, --namespace NAME      RAM namespace (default: $NAMESPACE)
  -m, --mode MODE           auto, httpproxy, or ingress (default: $MODE)
                            auto selects httpproxy when the namespace has
                            an HTTPProxy, and ingress when it has none.
      --httpproxy NAME      HTTPProxy to change. Default: the HTTPProxy
                            retrieval-agent-manager-ingress, or else the one
                            HTTPProxy in the namespace that includes others.
      --base-path PATH      Path in front of /a2a. Default: the route prefix
                            of the retrieval-agent-manager-app HTTPProxy, or
                            else /SASRetrievalAgentManager.
      --host FQDN|URL       Public host name, or a URL such as https://host or
                            https://host/ram-b. A URL path is the prefix of
                            the RAM installation on a shared host.
                            The httpproxy mode reads it from the HTTPProxy.
                            The ingress mode requires it.
      --scheme SCHEME       URL scheme for output and checks (default: $SCHEME)
      --ingress-class NAME  Ingress class for the ingress mode
      --tls-secret NAME     TLS Secret for the ingress mode
      --wait                After expose, wait for the endpoint to answer
      --timeout SECONDS     Wait timeout (default: $TIMEOUT)
  -k, --insecure            Do not verify TLS certificates during the wait
      --dry-run             Show the change and validate it on the server only
  -h, --help                Show this help
EOF
}

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not found in PATH."
}

kc() { kubectl -n "$NAMESPACE" "$@"; }

dry_run_flag() {
  if $DRY_RUN; then printf -- '--dry-run=server'; fi
}

# ---- Argument parsing ----

COMMAND=""
AGENT_ID=""
while [ $# -gt 0 ]; do
  case "$1" in
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    -m|--mode) MODE="$2"; shift 2 ;;
    --httpproxy) HTTPPROXY_NAME="$2"; shift 2 ;;
    --base-path) BASE_PATH="$2"; shift 2 ;;
    --host) HOST="$2"; shift 2 ;;
    --scheme) SCHEME="$2"; shift 2 ;;
    --ingress-class) INGRESS_CLASS="$2"; shift 2 ;;
    --tls-secret) TLS_SECRET="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --wait) WAIT=true; shift ;;
    -k|--insecure) INSECURE=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "Unknown option '$1'. Run with --help." ;;
    *)
      if [ -z "$COMMAND" ]; then COMMAND="$1"
      elif [ -z "$AGENT_ID" ]; then AGENT_ID="$1"
      else die "Unexpected argument '$1'."
      fi
      shift ;;
  esac
done

[ -n "$COMMAND" ] || { usage; exit 1; }
normalize_base_path() {
  BASE_PATH="/${BASE_PATH#/}"
  BASE_PATH="${BASE_PATH%/}"
}

# Accept a host name or a URL in --host. A URL gives the scheme too.
# The path of the URL (for example /ram-b) is the prefix of the RAM
# installation on a shared host. The route host contains only the host name.
URL_PATH=""
if [[ "$HOST" == *://* ]]; then
  SCHEME="${HOST%%://*}"
  HOST="${HOST#*://}"
fi
if [[ "$HOST" == */* ]]; then
  URL_PATH="/${HOST#*/}"
  URL_PATH="${URL_PATH%%[?#]*}"
  URL_PATH="${URL_PATH%/}"
  HOST="${HOST%%/*}"
fi
HOST="$(printf '%s' "$HOST" | tr '[:upper:]' '[:lower:]')"

require kubectl
require jq

need_agent_id() {
  [ -n "$AGENT_ID" ] || die "The '$COMMAND' command requires an agent ID."
  # The agent ID becomes a label value, a URL path segment, and part of a
  # resource name. A RAM agent ID (a UUID) agrees with all three.
  [[ "$AGENT_ID" =~ ^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$ ]] ||
    die "Agent ID '$AGENT_ID' must contain only lowercase letters, digits, and '-' (63 characters maximum)."
}

# Find the routing mode, the HTTPProxy, the base path, and the host name.
# A RAM installation can have one of two Contour layouts:
#   - A root HTTPProxy "retrieval-agent-manager-ingress" with a virtualhost.
#   - A "hub" HTTPProxy without a virtualhost. A root HTTPProxy in a different
#     namespace includes the hub, and the hub includes the RAM HTTPProxies.
# The script adds routes to the HTTPProxy that it finds. It does not guess:
# if the result is not clear, it stops and asks for an option.
resolve_routing() {
  local proxies count candidates
  if [ "$MODE" = auto ] || { [ "$MODE" = httpproxy ] && [ -z "$HTTPPROXY_NAME" ]; }; then
    proxies="$(kc get httpproxy -o json 2>/dev/null)" ||
      die "Cannot list HTTPProxies in namespace '$NAMESPACE'. Use --mode ingress, or --mode httpproxy with --httpproxy NAME."
  fi

  case "$MODE" in
    httpproxy|ingress) ;;
    auto)
      count="$(jq '.items | length' <<<"$proxies")"
      if [ "$count" -gt 0 ]; then MODE=httpproxy; else MODE=ingress; fi
      log "Mode: $MODE (detected)" ;;
    *) die "Mode must be auto, httpproxy, or ingress." ;;
  esac

  if [ "$MODE" = httpproxy ] && [ -z "$HTTPPROXY_NAME" ]; then
    if jq -e '.items | any(.metadata.name == "retrieval-agent-manager-ingress")' <<<"$proxies" >/dev/null; then
      HTTPPROXY_NAME=retrieval-agent-manager-ingress
    else
      candidates="$(jq -r '.items[] | select((.spec.includes // []) | length > 0) | .metadata.name' <<<"$proxies")"
      count="$(printf '%s' "$candidates" | grep -c . || true)"
      if [ "$count" -ne 1 ]; then
        printf '%s\n' "$candidates" >&2
        die "Cannot select one HTTPProxy in namespace '$NAMESPACE' ($count HTTPProxies include others). Use --httpproxy NAME."
      fi
      HTTPPROXY_NAME="$candidates"
    fi
    log "HTTPProxy: $HTTPPROXY_NAME (detected)"
  fi

  if [ -z "$BASE_PATH" ]; then
    local detected
    detected="$(kc get httpproxy retrieval-agent-manager-app -o json 2>/dev/null |
      jq -r '[.spec.routes[]?.conditions[]?.prefix // empty] | first // empty' 2>/dev/null || true)"
    detected="${detected%/}"
    if [ -n "$detected" ]; then
      # A URL path in --host must agree with the RAM path in this namespace.
      # If not, the namespace is probably for a different RAM installation.
      if [ -n "$URL_PATH" ] && [ "$detected" != "$URL_PATH" ] && [[ "$detected" != "$URL_PATH"/* ]]; then
        die "The URL path '$URL_PATH' does not agree with the RAM path '$detected' in namespace '$NAMESPACE'. Examine --namespace, or use --base-path."
      fi
      BASE_PATH="$detected"
      log "Base path: $BASE_PATH (detected)"
    elif [ -n "$URL_PATH" ]; then
      case "$URL_PATH" in
        */SASRetrievalAgentManager) BASE_PATH="$URL_PATH" ;;
        *) BASE_PATH="$URL_PATH/SASRetrievalAgentManager" ;;
      esac
    else
      BASE_PATH=/SASRetrievalAgentManager
    fi
  fi
  normalize_base_path
}

route_path() { printf '%s/a2a/%s' "$BASE_PATH" "$1"; }

# In httpproxy mode, read the host name from the HTTPProxy. If the HTTPProxy
# has no virtualhost, follow the includes up to the root HTTPProxy. This step
# reads HTTPProxies in all namespaces. If that is not permitted, use --host.
resolve_host() {
  [ -z "$HOST" ] && [ "$MODE" = httpproxy ] || return 0
  local all
  all="$(kubectl get httpproxy -A -o json 2>/dev/null)" || all='{"items":[]}'
  HOST="$(jq -r --arg ns "$NAMESPACE" --arg name "$HTTPPROXY_NAME" '
    .items as $all
    | def fqdn($n; $ns; $depth):
        ([$all[] | select(.metadata.name == $n and .metadata.namespace == $ns)] | first) as $p
        | if $p == null or $depth > 5 then empty
          elif ($p.spec.virtualhost.fqdn // "") != "" then $p.spec.virtualhost.fqdn
          else
            $all[] | . as $q
            | select(any(.spec.includes[]?;
                .name == $n and (.namespace // $q.metadata.namespace) == $ns
                and ((.conditions // []) | length) == 0))
            | fqdn($q.metadata.name; $q.metadata.namespace; $depth + 1)
          end;
    [fqdn($name; $ns; 0)] | first // empty
  ' <<<"$all")"
  if [ -z "$HOST" ]; then
    HOST="$(kc get httpproxy "$HTTPPROXY_NAME" -o jsonpath='{.spec.virtualhost.fqdn}' 2>/dev/null || true)"
  fi
}

# Contour also serves Ingress resources, but it ignores the NGINX annotations
# that the ingress mode uses. Such an Ingress does not route correctly.
assert_ingress_not_contour() {
  local class="$INGRESS_CLASS" controller
  if [ -z "$class" ]; then
    class="$(kubectl get ingressclass -o json 2>/dev/null | jq -r '
      [.items[] | select(.metadata.annotations["ingressclass.kubernetes.io/is-default-class"] == "true")
       | .metadata.name] | first // empty' 2>/dev/null || true)"
  fi
  [ -n "$class" ] || return 0
  controller="$(kubectl get ingressclass "$class" -o jsonpath='{.spec.controller}' 2>/dev/null || true)"
  if [[ "$class" == *contour* || "$controller" == *contour* ]]; then
    die "Ingress class '$class' is Contour. The ingress mode needs NGINX. Use --mode httpproxy."
  fi
}

endpoint_url() {
  if [ -n "$HOST" ]; then
    printf '%s://%s%s' "$SCHEME" "$HOST" "$(route_path "$1")"
  else
    printf '<unknown-host>%s' "$(route_path "$1")"
  fi
}

# ---- Agent Service discovery ----

# Print "<agent-id><TAB><service>" for each production A2A Service that has a
# Running and Ready Pod. These are the same conditions that the RAM UI
# extension uses.
ready_services() {
  local selector="$WORKLOAD_LABEL=agent,dev-server=false"
  if [ -n "${1:-}" ]; then selector="$selector,$AGENT_LABEL=$1"; fi
  local services pods
  services="$(kc get svc -l "$selector" -o json)"
  pods="$(kc get pods -l "$selector" -o json)"
  jq -r --argjson pods "$pods" --arg label "$AGENT_LABEL" --argjson port "$A2A_PORT" '
    [ $pods.items[]
      | select(.metadata.deletionTimestamp == null and .status.phase == "Running")
      | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))
    ] as $ready
    | .items[]
    | select(.metadata.deletionTimestamp == null)
    | select((.metadata.labels[$label] // "") != "")
    | select((.spec.selector // {}) | length > 0)
    | select(any(.spec.ports[]?; .port == $port and ((.protocol // "TCP") == "TCP")))
    | . as $svc
    | select(any($ready[];
        .metadata.labels[$label] == $svc.metadata.labels[$label]
        and (.metadata.labels as $podLabels
             | $svc.spec.selector | to_entries | all(.value == $podLabels[.key]))))
    | [.metadata.labels[$label], .metadata.name] | @tsv
  ' <<<"$services"
}

agent_service() {
  local found count
  found="$(ready_services "$AGENT_ID")"
  count="$(printf '%s' "$found" | grep -c . || true)"
  if [ "$count" -eq 0 ]; then
    die "No ready production A2A Service for agent '$AGENT_ID' in namespace '$NAMESPACE'. Deploy the champion configuration of the agent to production, then try again."
  fi
  if [ "$count" -gt 1 ]; then
    printf '%s\n' "$found" >&2
    die "Multiple production A2A Services match agent '$AGENT_ID'. The script does not guess."
  fi
  printf '%s' "$found" | cut -f2
}

# ---- httpproxy mode ----

# A route that this script adds. It is the same route that the RAM UI
# extension adds.
httpproxy_route_json() {
  jq -n --arg prefix "$1" --arg service "$2" --argjson port "$A2A_PORT" '{
    conditions: [{prefix: $prefix}],
    services: [{name: $service, port: $port}],
    pathRewritePolicy: {replacePrefix: [{prefix: $prefix, replacement: "/"}]}
  }'
}

# A route is "ours" when it has one Service on port 8001 and rewrites its
# prefix to "/". Any other route on the same prefix is a conflict.
JQ_ROUTE_IS_A2A='
  (.services | length) == 1 and .services[0].port == $port
  and ((.pathRewritePolicy.replacePrefix // []) | length) == 1
  and .pathRewritePolicy.replacePrefix[0].replacement == "/"
  and ((.pathRewritePolicy.replacePrefix[0].prefix // $prefix) == $prefix)
'

expose_httpproxy() {
  local service="$1" prefix proxy existing patch
  prefix="$(route_path "$AGENT_ID")"
  log "Reading HTTPProxy '$HTTPPROXY_NAME'..."
  proxy="$(kc get httpproxy "$HTTPPROXY_NAME" -o json)"

  existing="$(jq -c --arg prefix "$prefix" '
    [(.spec.routes // [])[] | select(any(.conditions[]?; .prefix == $prefix))]
  ' <<<"$proxy")"
  if [ "$(jq length <<<"$existing")" -gt 0 ]; then
    if jq -e --arg prefix "$prefix" --arg service "$service" --argjson port "$A2A_PORT" "
        length == 1 and (.[0] | ($JQ_ROUTE_IS_A2A) and .services[0].name == \$service)
      " <<<"$existing" >/dev/null; then
      log "HTTPProxy already routes '$prefix' to $service:$A2A_PORT. Nothing to do."
      return 0
    fi
    jq . <<<"$existing" >&2
    die "HTTPProxy '$HTTPPROXY_NAME' already has a different route for '$prefix'. The script did not change it. Run 'delete $AGENT_ID' first if this route is stale."
  fi

  # The "test" operation makes the patch fail if another client changed the
  # HTTPProxy after the read above.
  patch="$(jq -c --argjson route "$(httpproxy_route_json "$prefix" "$service")" '
    [ {op: "test", path: "/metadata/resourceVersion", value: .metadata.resourceVersion},
      if .spec.routes == null
      then {op: "add", path: "/spec/routes", value: [$route]}
      else {op: "add", path: "/spec/routes/-", value: $route}
      end ]
  ' <<<"$proxy")"

  log "JSON patch for HTTPProxy '$HTTPPROXY_NAME':"
  jq . <<<"$patch" >&2
  kc patch httpproxy "$HTTPPROXY_NAME" --type=json -p "$patch" $(dry_run_flag) >&2
  CHANGE_SENT=true
  $DRY_RUN || check_httpproxy_status
}

delete_httpproxy() {
  local prefix proxy indexes patch
  prefix="$(route_path "$AGENT_ID")"
  proxy="$(kc get httpproxy "$HTTPPROXY_NAME" -o json)"
  indexes="$(jq -c --arg prefix "$prefix" '
    [(.spec.routes // []) | to_entries[] | select(any(.value.conditions[]?; .prefix == $prefix)) | .key]
  ' <<<"$proxy")"
  if [ "$(jq length <<<"$indexes")" -eq 0 ]; then
    log "HTTPProxy '$HTTPPROXY_NAME' has no route for '$prefix'. Nothing to do."
    return 0
  fi
  if ! jq -e --arg prefix "$prefix" --argjson port "$A2A_PORT" --argjson idx "$indexes" "
      [.spec.routes[\$idx[]] | ($JQ_ROUTE_IS_A2A)] | all
    " <<<"$proxy" >/dev/null; then
    die "The route for '$prefix' is not an A2A route. The script did not delete it."
  fi
  # Remove the highest index first, so that each remaining index stays correct.
  patch="$(jq -c --argjson idx "$indexes" '
    [ {op: "test", path: "/metadata/resourceVersion", value: .metadata.resourceVersion} ]
    + [ $idx | sort | reverse | .[] | {op: "remove", path: "/spec/routes/\(.)"} ]
  ' <<<"$proxy")"
  log "JSON patch for HTTPProxy '$HTTPPROXY_NAME':"
  jq . <<<"$patch" >&2
  kc patch httpproxy "$HTTPPROXY_NAME" --type=json -p "$patch" $(dry_run_flag) >&2
  CHANGE_SENT=true
  $DRY_RUN || check_httpproxy_status
}

check_httpproxy_status() {
  local status="" description="" i
  log "Waiting for Contour to process the HTTPProxy..."
  for i in 1 2 3 4 5; do
    sleep 2
    status="$(kc get httpproxy "$HTTPPROXY_NAME" -o jsonpath='{.status.currentStatus}')"
    description="$(kc get httpproxy "$HTTPPROXY_NAME" -o jsonpath='{.status.description}')"
    [ "$status" = valid ] && break
  done
  log "HTTPProxy status: $status - $description"
  [ "$status" = valid ] || die "HTTPProxy '$HTTPPROXY_NAME' is not valid. Examine it before you use the route."
}

list_httpproxy() {
  kc get httpproxy "$HTTPPROXY_NAME" -o json | jq -r --arg base "$BASE_PATH/a2a/" '
    (.spec.routes // [])[]
    | .conditions[]?.prefix as $prefix
    | select($prefix != null and ($prefix | startswith($base)))
    | ($prefix | ltrimstr($base)) as $agent
    | select($agent != "" and ($agent | contains("/") | not))
    | [$agent, (.services[0].name // ""), $prefix] | @tsv
  '
}

# ---- ingress mode ----

ingress_name() { printf '%s%s' "$RESOURCE_PREFIX" "$AGENT_ID"; }

expose_ingress() {
  local service="$1" prefix name existing manifest
  prefix="$(route_path "$AGENT_ID")"
  name="$(ingress_name)"

  if existing="$(kc get ingress "$name" -o json 2>/dev/null)"; then
    if jq -e --arg agent "$AGENT_ID" --arg managed "$MANAGED_LABEL" --arg label "$AGENT_LABEL" \
        --arg host "$HOST" --arg path "$prefix(/|\$)(.*)" --arg service "$service" --argjson port "$A2A_PORT" '
        .metadata.labels[$managed] == "true" and .metadata.labels[$label] == $agent
        and any(.spec.rules[]?; .host == $host and any(.http.paths[]?;
              .path == $path and .backend.service.name == $service and .backend.service.port.number == $port))
      ' <<<"$existing" >/dev/null; then
      log "Ingress '$name' already routes '$prefix' to $service:$A2A_PORT. Nothing to do."
      return 0
    fi
    die "Ingress '$name' already exists with different routing. The script did not change it."
  fi

  manifest="$(jq -n \
    --arg name "$name" --arg namespace "$NAMESPACE" --arg agent "$AGENT_ID" \
    --arg managed "$MANAGED_LABEL" --arg label "$AGENT_LABEL" \
    --arg host "$HOST" --arg path "$prefix(/|\$)(.*)" --arg service "$service" --argjson port "$A2A_PORT" \
    --arg class "$INGRESS_CLASS" --arg tls "$TLS_SECRET" '
    {
      apiVersion: "networking.k8s.io/v1",
      kind: "Ingress",
      metadata: {
        name: $name, namespace: $namespace,
        labels: {($managed): "true", ($label): $agent, "app.kubernetes.io/managed-by": "a2a-expose-example"},
        annotations: {
          "nginx.ingress.kubernetes.io/rewrite-target": "/$2",
          "nginx.ingress.kubernetes.io/use-regex": "true"
        }
      },
      spec: ({
        rules: [{host: $host, http: {paths: [{
          path: $path, pathType: "ImplementationSpecific",
          backend: {service: {name: $service, port: {number: $port}}}
        }]}}]
      }
      + (if $class != "" then {ingressClassName: $class} else {} end)
      + (if $tls != "" then {tls: [{hosts: [$host], secretName: $tls}]} else {} end))
    }')"

  log "Ingress to create:"
  jq . <<<"$manifest" >&2
  kc create -f - $(dry_run_flag) <<<"$manifest" >&2
}

delete_ingress() {
  local name existing
  name="$(ingress_name)"
  if ! existing="$(kc get ingress "$name" -o json 2>/dev/null)"; then
    log "Ingress '$name' does not exist. Nothing to do."
    return 0
  fi
  jq -e --arg agent "$AGENT_ID" --arg managed "$MANAGED_LABEL" --arg label "$AGENT_LABEL" '
    .metadata.labels[$managed] == "true" and .metadata.labels[$label] == $agent
  ' <<<"$existing" >/dev/null || die "Ingress '$name' is not an A2A Ingress for this agent. The script did not delete it."
  kc delete ingress "$name" $(dry_run_flag) >&2
  CHANGE_SENT=true
}

list_ingress() {
  kc get ingress -l "$MANAGED_LABEL=true" -o json | jq -r --arg label "$AGENT_LABEL" '
    .items[]
    | [ .metadata.labels[$label],
        (.spec.rules[0].http.paths[0].backend.service.name // ""),
        (.spec.rules[0].http.paths[0].path // "" | sub("\\(/\\|\\$\\)\\(\\.\\*\\)$"; "")) ]
    | @tsv
  '
}

# ---- Endpoint check ----

# An A2A server answers a GET on its root with HTTP 405 (Method Not Allowed).
# HTTP 404, gateway errors, and HTML pages mean that the route is not ready.
wait_ready() {
  require curl
  local url curl_opts=(-s --max-time 10) deadline code card
  url="$(endpoint_url "$AGENT_ID")"
  [ -n "$HOST" ] || die "The host name is unknown. Use --host."
  $INSECURE && curl_opts+=(-k)
  deadline=$((SECONDS + TIMEOUT))
  log "Waiting for $url (timeout ${TIMEOUT}s)..."
  while :; do
    code="$(curl "${curl_opts[@]}" -o /dev/null -w '%{http_code}' "$url" || true)"
    if [ "$code" = 405 ]; then
      if card="$(curl "${curl_opts[@]}" -f "$url/.well-known/agent-card.json")" && jq -e 'type == "object"' <<<"$card" >/dev/null 2>&1; then
        log "Endpoint is ready. Agent card:"
        jq . <<<"$card"
        return 0
      fi
    fi
    [ "$SECONDS" -lt "$deadline" ] || die "The endpoint did not become ready in ${TIMEOUT}s (last HTTP status: ${code:-none})."
    sleep 3
  done
}

# ---- Commands ----

case "$COMMAND" in
  agents)
    printf 'AGENT_ID\tSERVICE\n'
    ready_services ""
    ;;
  list)
    resolve_routing
    resolve_host
    printf 'AGENT_ID\tSERVICE\tURL\n'
    if [ "$MODE" = httpproxy ]; then rows="$(list_httpproxy)"; else rows="$(list_ingress)"; fi
    while IFS=$'\t' read -r agent service _; do
      if [ -n "$agent" ]; then
        printf '%s\t%s\t%s\n' "$agent" "$service" "$(endpoint_url "$agent")"
      fi
    done <<<"$rows"
    ;;
  expose)
    need_agent_id
    resolve_routing
    resolve_host
    if [ "$MODE" = ingress ]; then
      [ -n "$HOST" ] || die "The ingress mode requires --host."
      assert_ingress_not_contour
    fi
    if [ "$MODE" = ingress ] &&
       ! [[ "$HOST" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$ ]]; then
      die "Host '$HOST' is not a valid Ingress host name. Use only the DNS name, for example ram.example.com (no port)."
    fi
    log "Looking for the production A2A Service of agent '$AGENT_ID' in namespace '$NAMESPACE'..."
    service="$(agent_service)"
    log "Found Service: $service:$A2A_PORT"
    if [ "$MODE" = httpproxy ]; then expose_httpproxy "$service"; else expose_ingress "$service"; fi
    if $DRY_RUN; then
      log "Dry run: the server validated the change. Nothing was changed."
      log "A2A endpoint after the change: $(endpoint_url "$AGENT_ID")"
      exit 0
    fi
    log "A2A endpoint: $(endpoint_url "$AGENT_ID")"
    log "Agent card:   $(endpoint_url "$AGENT_ID")/.well-known/agent-card.json"
    if $WAIT; then wait_ready; fi
    ;;
  delete)
    need_agent_id
    resolve_routing
    if [ "$MODE" = httpproxy ]; then delete_httpproxy; else delete_ingress; fi
    if $DRY_RUN && $CHANGE_SENT; then log "Dry run: the server validated the change. Nothing was changed."; fi
    ;;
  wait)
    need_agent_id
    resolve_routing
    resolve_host
    wait_ready
    ;;
  *)
    die "Unknown command '$COMMAND'. Run with --help."
    ;;
esac
