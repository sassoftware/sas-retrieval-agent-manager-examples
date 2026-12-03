# Expose an A2A endpoint without the RAM UI extension

This example shows how to expose a SAS Retrieval Agent Manager (RAM) agent
as an Agent-to-Agent (A2A) endpoint.

| File | Description |
| ---- | ----------- |
| [`expose-a2a.sh`](expose-a2a.sh) | Bash script. Uses `kubectl`, `jq`, and `curl`. |
| [`Expose-A2A.ps1`](Expose-A2A.ps1) | PowerShell script. Uses `kubectl`. Written for Windows PowerShell 5.1 and PowerShell 7. |

The two scripts have the same commands and the same checks.

## How it works

Each RAM agent that runs in production has a Kubernetes Service. A Service is
a stable network name for a set of Pods. The A2A server of the agent listens
on TCP port `8001` of that Service. The Service is internal to the cluster.

The script makes a route from a public path to that Service:

```text
https://<host>/SASRetrievalAgentManager/a2a/<agent-id>/...  ->  <service>:8001/...
```

The route removes the `/SASRetrievalAgentManager/a2a/<agent-id>` prefix before
it sends the request to the agent. Thus the agent card at
`/.well-known/agent-card.json` on the agent is available at:

```text
https://<host>/SASRetrievalAgentManager/a2a/<agent-id>/.well-known/agent-card.json
```

### Find the agent Service

The script uses a Service only when all of these conditions are true:

- The Service has the labels `sas-retagentmgr/workload-type=agent`,
  `sas-retagentmgr/agent-id=<agent-id>`, and `dev-server=false`.
  The `dev-server=false` label identifies the production server.
  A development server has `dev-server=true`.
- The Service has TCP port `8001`.
- The Service selects at least one Pod that is `Running` and `Ready`.
  That Pod also has `dev-server=false`.

If no Service agrees with these conditions, the script stops.
If more than one Service agrees, the script stops. It does not guess.

### Routing modes

The script has two routing modes. Use the mode that agrees with the ingress
controller of your cluster. With `--mode auto` (the default), the script
selects `httpproxy` if the RAM namespace has an HTTPProxy. If the namespace
has no HTTPProxy, it selects `ingress`. If the script cannot read the
HTTPProxies, it stops. It does not select a mode that can be incorrect.

**`httpproxy` mode (Contour).** An HTTPProxy is the Contour resource that
routes external HTTP traffic. A root HTTPProxy has the host name
(`spec.virtualhost.fqdn`). A root HTTPProxy can include other HTTPProxies.
The script adds one route for each agent to one HTTPProxy:

```yaml
- conditions:
    - prefix: <base-path>/a2a/<agent-id>
  services:
    - name: <service>
      port: 8001
  pathRewritePolicy:
    replacePrefix:
      - prefix: <base-path>/a2a/<agent-id>
        replacement: /
```

The script finds the HTTPProxy, the base path, and the host name in the RAM
namespace. It knows two RAM layouts:

| Layout | HTTPProxy that the script changes | Base path | Host name |
| ------ | --------------------------------- | --------- | --------- |
| One RAM installation on a host | `retrieval-agent-manager-ingress` (a root HTTPProxy) | `/SASRetrievalAgentManager` | `spec.virtualhost.fqdn` of that HTTPProxy |
| More than one RAM installation on a shared host. Each installation has a path prefix, for example `/ram-b`. | The "hub" HTTPProxy of the installation, for example `ram-b-hub`. This is the one HTTPProxy in the namespace that includes other HTTPProxies. A root HTTPProxy in a different namespace includes the hub. | The route prefix of the `retrieval-agent-manager-app` HTTPProxy, for example `/ram-b/SASRetrievalAgentManager` | `spec.virtualhost.fqdn` of the root HTTPProxy. The script follows the includes from the hub to the root. |

Example of the shared-host layout:

```text
ram-installs/ram-ingress-root              fqdn: ram.example.com
  include ram-inst-ram-b/ram-b-hub         (no fqdn)
    include retrieval-agent-manager-app    /ram-b/SASRetrievalAgentManager
    include retrieval-agent-manager-api    /ram-b/SASRetrievalAgentManager/api
    route   (added by the script)          /ram-b/SASRetrievalAgentManager/a2a/<agent-id>
```

If the script cannot select one HTTPProxy, it stops. Then use `--httpproxy`.
If it cannot find the host name (for example, you cannot read HTTPProxies in
all namespaces), use `--host`.

**`ingress` mode (NGINX).** The script creates one Ingress for each agent, with
the name `retrieval-agent-manager-a2a-<agent-id>`. The Ingress is in the RAM
namespace, because the Service is in that namespace. It uses the NGINX
`rewrite-target` annotation to remove the prefix. You must give the host name
with `--host`. Contour also serves Ingress resources, but it ignores these
NGINX annotations. Thus the script stops if the Ingress class is Contour.

The route format, the Ingress name, and the `ram-extension/a2a-endpoint` and
`sas-retagentmgr/agent-id` labels are the same as the RAM UI extension uses.

## Prerequisites

1. Deploy the champion configuration of the agent to production in RAM.
   The champion configuration is the agent experiment that has the status
   `champion`. RAM then starts the production A2A server of the agent.
2. Ensure that the description and at least 1 skill is filled in for the agent card.
3. Get the agent ID from RAM. The agent ID is also the value of the
   `sas-retagentmgr/agent-id` label on the agent Service.
4. Install `kubectl`. For the Bash script, also install `jq` and `curl`.
5. Set your `kubectl` context to the cluster where RAM runs.
6. Make sure that your Kubernetes user has these permissions in the RAM
   namespace (default: `retagentmgr`):

   ```yaml
   rules:
     - apiGroups: [""]
       resources: ["services", "pods"]
       verbs: ["list"]
     # httpproxy mode:
     - apiGroups: ["projectcontour.io"]
       resources: ["httpproxies"]
       verbs: ["get", "patch"]
     # ingress mode:
     - apiGroups: ["networking.k8s.io"]
       resources: ["ingresses"]
       verbs: ["get", "list", "create", "delete"]
   ```

The script does not check the champion configuration through the RAM API.
It checks only that a production A2A Service is ready. The RAM UI extension
does both checks.

## Usage

### Bash

```bash
cd scripts/a2a-expose

# List the agents that have a ready production A2A Service.
./expose-a2a.sh agents

# Show the change, and let the Kubernetes API server validate it.
# The script does not change the cluster.
./expose-a2a.sh expose <agent-id> --dry-run

# Expose the agent. Then wait until the endpoint answers and show the agent card.
./expose-a2a.sh expose <agent-id> --wait

# List the exposed endpoints.
./expose-a2a.sh list

# Remove the endpoint. The agent continues to run.
./expose-a2a.sh delete <agent-id>
```

For an installation with a path prefix on a shared host, give the RAM
namespace. You can give the URL of the installation. The script then makes
sure that the URL path agrees with the RAM path in the namespace:

```bash
./expose-a2a.sh expose <agent-id> -n ram-inst-ram-b \
  --host https://ram.example.com/ram-b
```

For NGINX, give the mode and the host name:

```bash
./expose-a2a.sh expose <agent-id> --mode ingress \
  --host ram.example.com --ingress-class nginx --tls-secret ram-tls
```

### PowerShell

```powershell
cd scripts\a2a-expose

.\Expose-A2A.ps1 agents
.\Expose-A2A.ps1 expose <agent-id> -DryRun
.\Expose-A2A.ps1 expose <agent-id> -Wait
.\Expose-A2A.ps1 list
.\Expose-A2A.ps1 delete <agent-id>

.\Expose-A2A.ps1 expose <agent-id> -Namespace ram-inst-ram-b `
  -HostName https://ram.example.com/ram-b

.\Expose-A2A.ps1 expose <agent-id> -Mode ingress `
  -HostName ram.example.com -IngressClass nginx -TlsSecret ram-tls
```

### Options

| Bash option | PowerShell parameter | Default | Description |
| ----------- | -------------------- | ------- | ----------- |
| `-n`, `--namespace` | `-Namespace` | `retagentmgr` | RAM namespace. The agent Services and the routes are in this namespace. |
| `-m`, `--mode` | `-Mode` | `auto` | `auto`, `httpproxy`, or `ingress`. |
| `--httpproxy` | `-HttpProxyName` | Detected | HTTPProxy that the `httpproxy` mode changes. See [Routing modes](#routing-modes). |
| `--base-path` | `-BasePath` | Detected | Path in front of `/a2a/<agent-id>`. If the script cannot find it, it uses the URL path of `--host` with `/SASRetrievalAgentManager`, or else `/SASRetrievalAgentManager`. |
| `--host` | `-HostName` | Detected | Public host name, for example `ram.example.com`. You can also give a URL, for example `https://ram.example.com/ram-b`. The script uses the scheme of the URL. The URL path is the prefix of the RAM installation. It must agree with the detected base path. Necessary for the `ingress` mode. |
| `--scheme` | `-Scheme` | `https` | URL scheme for the output and for the wait. |
| `--ingress-class` | `-IngressClass` | Cluster default | Ingress class for the `ingress` mode. |
| `--tls-secret` | `-TlsSecret` | None | TLS Secret for the `ingress` mode. The Secret must be in the RAM namespace. |
| `--wait` | `-Wait` | Off | After `expose`, wait for the endpoint. |
| `--timeout` | `-TimeoutSeconds` | `120` | Time limit for the wait, in seconds. |
| `-k`, `--insecure` | `-Insecure` | Off | Do not verify TLS certificates during the wait. PowerShell 7 only. |
| `--dry-run` | `-DryRun` | Off | Show the change and validate it with `--dry-run=server`. Do not change the cluster. |

The Bash script also reads these environment variables as defaults:
`A2A_NAMESPACE`, `A2A_MODE`, `A2A_HTTPPROXY_NAME`, `A2A_BASE_PATH`, `A2A_HOST`,
`A2A_SCHEME`, `A2A_INGRESS_CLASS`, `A2A_TLS_SECRET`, and `A2A_WAIT_TIMEOUT`.

## Examine the endpoint

The `wait` command and the `--wait` option do this check:

1. Send a GET request to the endpoint root again and again. An A2A server
   answers a GET request on its root with HTTP `405 Method Not Allowed`.
   HTTP `404`, gateway errors, and HTML pages tell that the route is not ready.
2. Get `/.well-known/agent-card.json` and show it.

You can also do the check manually:

```bash
curl -i https://<host>/SASRetrievalAgentManager/a2a/<agent-id>
curl https://<host>/SASRetrievalAgentManager/a2a/<agent-id>/.well-known/agent-card.json
```

A different A2A client can now use the URL
`https://<host>/SASRetrievalAgentManager/a2a/<agent-id>`.

## Safety checks

- The script does not change a route that it did not make. If the route path
  already goes to a different backend, the script stops with an error.
- If the correct route already exists, the script does not change it.
  You can run `expose` again safely.
- The `httpproxy` mode sends a JSON patch with a `test` operation on
  `metadata.resourceVersion`. If a different client changes the HTTPProxy
  at the same time, the patch fails. Run the command again.
- After a change, the script waits until Contour reports the HTTPProxy as
  `valid`. If the HTTPProxy is not valid, the script stops with an error.
- `delete` removes only the A2A route or the A2A Ingress of the agent.
  The agent continues to run.

## Limits

- In `httpproxy` mode, the script changes an HTTPProxy that the RAM Helm
  chart installs (`retrieval-agent-manager-ingress` or the hub). A RAM
  upgrade, or a GitOps synchronization (for example, Argo CD), can replace
  the HTTPProxy and remove the route. After each RAM upgrade, run `list`.
  If the route is not there, run `expose` again.
- The script does not read the `conditions` of HTTPProxy includes. If an
  include between the root and the changed HTTPProxy has a prefix condition,
  Contour adds that prefix to the route. Then give `--base-path` and
  `--host` yourself.
- When RAM deploys a new production server, the Service name can change.
  Then the route goes to the old Service. Run `delete`, then `expose`, to
  move the route to the new Service.
- The endpoint has the same authentication as the RAM ingress. The script
  does not add authentication.
