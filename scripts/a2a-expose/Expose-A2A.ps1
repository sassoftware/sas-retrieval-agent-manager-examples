<#
.SYNOPSIS
    Expose a SAS Retrieval Agent Manager (RAM) agent as a public Agent-to-Agent
    (A2A) endpoint. This script uses only kubectl. It does not require the RAM
    UI extension.

.DESCRIPTION
    The script routes <BasePath>/a2a/<AgentId> to the production A2A Service of
    the agent (TCP port 8001) and rewrites the path prefix to "/".

    Two routing modes are available:
      httpproxy  Add a route to a RAM Contour HTTPProxy. The script finds the
                 HTTPProxy, the base path, and the host name in the namespace.
      ingress    Create one NGINX Ingress for each agent.

    Commands:
      agents   List agents that have a ready production A2A Service.
      list     List exposed A2A endpoints.
      expose   Expose the agent as an A2A endpoint.
      delete   Remove the A2A endpoint. The agent continues to run.
      wait     Wait for the endpoint, then show its agent card.

.EXAMPLE
    .\Expose-A2A.ps1 agents
    .\Expose-A2A.ps1 expose 0f8c2a4e-1b7d-4c3a-9e55-2d6f1a8b3c90 -DryRun
    .\Expose-A2A.ps1 expose 0f8c2a4e-1b7d-4c3a-9e55-2d6f1a8b3c90 -Wait
    .\Expose-A2A.ps1 expose 0f8c2a4e-1b7d-4c3a-9e55-2d6f1a8b3c90 -Mode ingress -HostName ram.example.com
    .\Expose-A2A.ps1 expose 0f8c2a4e-1b7d-4c3a-9e55-2d6f1a8b3c90 -Namespace ram-inst-ram-b -HostName https://ram.example.com/ram-b
    .\Expose-A2A.ps1 delete 0f8c2a4e-1b7d-4c3a-9e55-2d6f1a8b3c90
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet("agents", "list", "expose", "delete", "wait")]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$AgentId,

    [string]$Namespace = "retagentmgr",

    [ValidateSet("auto", "httpproxy", "ingress")]
    [string]$Mode = "auto",

    # HTTPProxy to change. Default: the HTTPProxy retrieval-agent-manager-ingress,
    # or else the one HTTPProxy in the namespace that includes others.
    [string]$HttpProxyName,

    # Path in front of /a2a. Default: the route prefix of the
    # retrieval-agent-manager-app HTTPProxy, or else /SASRetrievalAgentManager.
    [string]$BasePath,

    # Public host name, or a URL such as https://host or https://host/ram-b.
    # A URL path is the prefix of the RAM installation on a shared host.
    # The httpproxy mode reads the host name from the HTTPProxy chain.
    # The ingress mode requires it.
    [string]$HostName,

    [string]$Scheme = "https",
    [string]$IngressClass,
    [string]$TlsSecret,
    [switch]$Wait,
    [int]$TimeoutSeconds = 120,

    # Do not verify TLS certificates during the wait (PowerShell 7 only).
    [switch]$Insecure,

    # Show the change and validate it on the server only.
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$ChangeSent = $false

# These values match the RAM agent deployment and the RAM UI extension.
$A2APort        = 8001
$AgentLabel     = "sas-retagentmgr/agent-id"
$WorkloadLabel  = "sas-retagentmgr/workload-type"
$ManagedLabel   = "ram-extension/a2a-endpoint"
$ResourcePrefix = "retrieval-agent-manager-a2a-"

# Accept a host name or a URL in -HostName. A URL gives the scheme too.
# The path of the URL (for example /ram-b) is the prefix of the RAM
# installation on a shared host. The route host contains only the host name.
$UrlPath = ""
if ($HostName) {
    if ($HostName -match '^([A-Za-z][A-Za-z0-9+.-]*)://(.*)$') {
        $Scheme = $Matches[1]
        $HostName = $Matches[2]
    }
    $slash = $HostName.IndexOf("/")
    if ($slash -ge 0) {
        $UrlPath = ("/" + $HostName.Substring($slash + 1)) -replace '[?#].*$', ''
        $UrlPath = $UrlPath.TrimEnd("/")
        $HostName = $HostName.Substring(0, $slash)
    }
    $HostName = $HostName.ToLowerInvariant()
}

function Write-Step([string]$Message) { Write-Host "==> $Message" }

function Stop-WithError([string]$Message) {
    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    Stop-WithError "'kubectl' is required but not found in PATH."
}

# Run kubectl in the RAM namespace. Returns an object with Ok and Out.
# Windows PowerShell 5.1 stops on native stderr when ErrorActionPreference is
# Stop, so this function uses Continue and examines the exit code.
function Invoke-Kubectl {
    param([string[]]$Arguments, [switch]$Require)
    $ErrorActionPreference = "Continue"
    $output = & kubectl -n $Namespace @Arguments 2>$null
    $ok = ($LASTEXITCODE -eq 0)
    if ($Require -and -not $ok) {
        Stop-WithError "kubectl $($Arguments -join ' ') failed (exit code $LASTEXITCODE)."
    }
    [pscustomobject]@{ Ok = $ok; Out = ($output -join "`n") }
}

# Run kubectl and show its output. Stop when kubectl fails.
function Invoke-KubectlChange {
    param([string[]]$Arguments)
    if ($DryRun) { $Arguments += "--dry-run=server" }
    & kubectl -n $Namespace @Arguments
    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "kubectl $($Arguments -join ' ') failed (exit code $LASTEXITCODE)."
    }
    $script:ChangeSent = $true
}

# Write JSON to a temporary .json file. UTF-8 without a byte order mark.
function New-JsonFile([string]$Json) {
    $path = Join-Path ([IO.Path]::GetTempPath()) ("a2a-" + [guid]::NewGuid().ToString() + ".json")
    [IO.File]::WriteAllText($path, $Json)
    $path
}

function Assert-AgentId {
    if (-not $AgentId) { Stop-WithError "The '$Command' command requires an agent ID." }
    # The agent ID becomes a label value, a URL path segment, and part of a
    # resource name. A RAM agent ID (a UUID) agrees with all three.
    if ($AgentId -cnotmatch '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$') {
        Stop-WithError "Agent ID '$AgentId' must contain only lowercase letters, digits, and '-' (63 characters maximum)."
    }
}

# Find the routing mode, the HTTPProxy, the base path, and the host name.
# A RAM installation can have one of two Contour layouts:
#   - A root HTTPProxy "retrieval-agent-manager-ingress" with a virtualhost.
#   - A "hub" HTTPProxy without a virtualhost. A root HTTPProxy in a different
#     namespace includes the hub, and the hub includes the RAM HTTPProxies.
# The script adds routes to the HTTPProxy that it finds. It does not guess:
# if the result is not clear, it stops and asks for a parameter.
function Resolve-Routing {
    $proxies = @()
    if ($script:Mode -eq "auto" -or ($script:Mode -eq "httpproxy" -and -not $script:HttpProxyName)) {
        $result = Invoke-Kubectl get, httpproxy, "-o", "json"
        if (-not $result.Ok) {
            Stop-WithError "Cannot list HTTPProxies in namespace '$Namespace'. Use -Mode ingress, or -Mode httpproxy with -HttpProxyName."
        }
        $proxies = @(($result.Out | ConvertFrom-Json).items | Where-Object { $null -ne $_ })
    }

    if ($script:Mode -eq "auto") {
        if ($proxies.Count -gt 0) { $script:Mode = "httpproxy" } else { $script:Mode = "ingress" }
        Write-Step "Mode: $script:Mode (detected)"
    }

    if ($script:Mode -eq "httpproxy" -and -not $script:HttpProxyName) {
        if (@($proxies | Where-Object { $_.metadata.name -eq "retrieval-agent-manager-ingress" }).Count -gt 0) {
            $script:HttpProxyName = "retrieval-agent-manager-ingress"
        } else {
            $candidates = @($proxies | Where-Object { $_.spec.includes -and @($_.spec.includes).Count -gt 0 } |
                ForEach-Object { $_.metadata.name })
            if ($candidates.Count -ne 1) {
                $candidates | ForEach-Object { [Console]::Error.WriteLine("  - $_") }
                Stop-WithError "Cannot select one HTTPProxy in namespace '$Namespace' ($($candidates.Count) HTTPProxies include others). Use -HttpProxyName."
            }
            $script:HttpProxyName = $candidates[0]
        }
        Write-Step "HTTPProxy: $script:HttpProxyName (detected)"
    }

    if (-not $script:BasePath) {
        $detected = ""
        $app = Invoke-Kubectl get, httpproxy, "retrieval-agent-manager-app", "-o", "json"
        if ($app.Ok) {
            $appProxy = $app.Out | ConvertFrom-Json
            $prefixes = @($appProxy.spec.routes | ForEach-Object { $_.conditions } | ForEach-Object { $_.prefix } | Where-Object { $_ })
            if ($prefixes.Count -gt 0) { $detected = $prefixes[0].TrimEnd("/") }
        }
        if ($detected) {
            # A URL path in -HostName must agree with the RAM path in this
            # namespace. If not, the namespace is probably for a different RAM
            # installation.
            if ($UrlPath -and $detected -ne $UrlPath -and -not $detected.StartsWith("$UrlPath/")) {
                Stop-WithError "The URL path '$UrlPath' does not agree with the RAM path '$detected' in namespace '$Namespace'. Examine -Namespace, or use -BasePath."
            }
            $script:BasePath = $detected
            Write-Step "Base path: $detected (detected)"
        } elseif ($UrlPath) {
            if ($UrlPath.EndsWith("/SASRetrievalAgentManager")) { $script:BasePath = $UrlPath }
            else { $script:BasePath = "$UrlPath/SASRetrievalAgentManager" }
        } else {
            $script:BasePath = "/SASRetrievalAgentManager"
        }
    }
    $script:BasePath = "/" + $script:BasePath.Trim("/")
    if ($script:BasePath -eq "/") { $script:BasePath = "" }
}

# In httpproxy mode, read the host name from the HTTPProxy. If the HTTPProxy
# has no virtualhost, follow the includes up to the root HTTPProxy. This step
# reads HTTPProxies in all namespaces. If that is not permitted, use -HostName.
function Resolve-HostName {
    if ($script:HostName -or $script:Mode -ne "httpproxy") { return }
    $all = @()
    $result = Invoke-Kubectl get, httpproxy, "-A", "-o", "json"
    if ($result.Ok) { $all = @(($result.Out | ConvertFrom-Json).items | Where-Object { $null -ne $_ }) }

    $name = $script:HttpProxyName
    $ns = $Namespace
    for ($depth = 0; $depth -le 5; $depth++) {
        $proxy = $all | Where-Object { $_.metadata.name -eq $name -and $_.metadata.namespace -eq $ns } | Select-Object -First 1
        if ($null -eq $proxy) { break }
        if ($proxy.spec.virtualhost.fqdn) { $script:HostName = $proxy.spec.virtualhost.fqdn; return }
        $parent = $all | Where-Object {
            $q = $_
            @($q.spec.includes | Where-Object {
                $includeNs = if ($_.namespace) { $_.namespace } else { $q.metadata.namespace }
                $_.name -eq $name -and $includeNs -eq $ns -and -not ($_.conditions -and @($_.conditions).Count -gt 0)
            }).Count -gt 0
        } | Select-Object -First 1
        if ($null -eq $parent) { break }
        $name = $parent.metadata.name
        $ns = $parent.metadata.namespace
    }

    $own = Invoke-Kubectl get, httpproxy, $script:HttpProxyName, "-o", "jsonpath={.spec.virtualhost.fqdn}"
    if ($own.Ok -and $own.Out.Trim()) { $script:HostName = $own.Out.Trim() }
}

# Contour also serves Ingress resources, but it ignores the NGINX annotations
# that the ingress mode uses. Such an Ingress does not route correctly.
function Assert-IngressNotContour {
    $class = $IngressClass
    if (-not $class) {
        $result = Invoke-Kubectl get, ingressclass, "-o", "json"
        if ($result.Ok) {
            $class = @(($result.Out | ConvertFrom-Json).items | Where-Object {
                $_.metadata.annotations.'ingressclass.kubernetes.io/is-default-class' -eq "true"
            } | ForEach-Object { $_.metadata.name }) | Select-Object -First 1
        }
    }
    if (-not $class) { return }
    $controller = ""
    $result = Invoke-Kubectl get, ingressclass, $class, "-o", "jsonpath={.spec.controller}"
    if ($result.Ok) { $controller = $result.Out }
    if ($class -like "*contour*" -or $controller -like "*contour*") {
        Stop-WithError "Ingress class '$class' is Contour. The ingress mode needs NGINX. Use -Mode httpproxy."
    }
}

function Get-RoutePath([string]$Id) { "$BasePath/a2a/$Id" }

function Get-EndpointUrl([string]$Id) {
    if ($script:HostName) { "${Scheme}://$($script:HostName)$(Get-RoutePath $Id)" }
    else { "<unknown-host>$(Get-RoutePath $Id)" }
}

# ---- Agent Service discovery ----

# Return the production A2A Services that have a Running and Ready Pod. These
# are the same conditions that the RAM UI extension uses.
function Get-ReadyServices([string]$Id) {
    $selector = "$WorkloadLabel=agent,dev-server=false"
    if ($Id) { $selector += ",$AgentLabel=$Id" }
    $services = @(((Invoke-Kubectl get, svc, "-l", $selector, "-o", "json" -Require).Out | ConvertFrom-Json).items)
    $pods = @(((Invoke-Kubectl get, pods, "-l", $selector, "-o", "json" -Require).Out | ConvertFrom-Json).items)

    $readyPods = @($pods | Where-Object {
        $null -eq $_.metadata.deletionTimestamp -and $_.status.phase -eq "Running" -and
        @($_.status.conditions | Where-Object { $_.type -eq "Ready" -and $_.status -eq "True" }).Count -gt 0
    })

    foreach ($service in $services) {
        if ($null -eq $service) { continue }
        $serviceAgent = $service.metadata.labels.$AgentLabel
        if (-not $serviceAgent -or $null -ne $service.metadata.deletionTimestamp) { continue }
        if ($null -eq $service.spec.selector) { continue }
        $selectorEntries = @($service.spec.selector.PSObject.Properties)
        if ($selectorEntries.Count -eq 0) { continue }
        $hasPort = @($service.spec.ports | Where-Object {
            $_.port -eq $A2APort -and (-not $_.protocol -or $_.protocol -eq "TCP")
        }).Count -gt 0
        if (-not $hasPort) { continue }

        foreach ($pod in $readyPods) {
            if ($pod.metadata.labels.$AgentLabel -ne $serviceAgent) { continue }
            $matchesSelector = $true
            foreach ($entry in $selectorEntries) {
                if ($pod.metadata.labels.($entry.Name) -ne $entry.Value) { $matchesSelector = $false; break }
            }
            if ($matchesSelector) {
                [pscustomobject]@{ AgentId = $serviceAgent; Service = $service.metadata.name }
                break
            }
        }
    }
}

function Get-AgentService {
    $found = @(Get-ReadyServices $AgentId)
    if ($found.Count -eq 0) {
        Stop-WithError "No ready production A2A Service for agent '$AgentId' in namespace '$Namespace'. Deploy the champion configuration of the agent to production, then try again."
    }
    if ($found.Count -gt 1) {
        $found | ForEach-Object { [Console]::Error.WriteLine("  - $($_.Service)") }
        Stop-WithError "Multiple production A2A Services match agent '$AgentId'. The script does not guess."
    }
    $found[0].Service
}

# ---- httpproxy mode ----

function Get-HttpProxy {
    (Invoke-Kubectl get, httpproxy, $HttpProxyName, "-o", "json" -Require).Out | ConvertFrom-Json
}

function Test-RouteHasPrefix($Route, [string]$Prefix) {
    @($Route.conditions | Where-Object { $_.prefix -eq $Prefix }).Count -gt 0
}

# A route is an A2A route when it has one Service on port 8001 and rewrites
# its prefix to "/". Any other route on the same prefix is a conflict.
function Test-IsA2ARoute($Route, [string]$Prefix) {
    if (-not $Route.services -or @($Route.services).Count -ne 1) { return $false }
    if (@($Route.services)[0].port -ne $A2APort) { return $false }
    $rewrites = $Route.pathRewritePolicy.replacePrefix
    if (-not $rewrites -or @($rewrites).Count -ne 1) { return $false }
    $rewrite = @($rewrites)[0]
    ($rewrite.replacement -eq "/") -and (-not $rewrite.prefix -or $rewrite.prefix -eq $Prefix)
}

function Invoke-HttpProxyPatch($Operations) {
    $json = ConvertTo-Json -InputObject @($Operations) -Depth 20
    Write-Step "JSON patch for HTTPProxy '$HttpProxyName':"
    Write-Host $json
    $file = New-JsonFile $json
    try {
        Invoke-KubectlChange patch, httpproxy, $HttpProxyName, "--type=json", "--patch-file=$file"
    } finally {
        Remove-Item $file -ErrorAction SilentlyContinue
    }
    if (-not $DryRun) { Assert-HttpProxyValid }
}

function Assert-HttpProxyValid {
    Write-Step "Waiting for Contour to process the HTTPProxy..."
    $status = ""
    $description = ""
    for ($i = 0; $i -lt 5; $i++) {
        Start-Sleep -Seconds 2
        $proxy = Get-HttpProxy
        $status = $proxy.status.currentStatus
        $description = $proxy.status.description
        if ($status -eq "valid") { break }
    }
    Write-Step "HTTPProxy status: $status - $description"
    if ($status -ne "valid") {
        Stop-WithError "HTTPProxy '$HttpProxyName' is not valid. Examine it before you use the route."
    }
}

function Add-HttpProxyRoute([string]$Service) {
    $prefix = Get-RoutePath $AgentId
    Write-Step "Reading HTTPProxy '$HttpProxyName'..."
    $proxy = Get-HttpProxy
    $routes = @($proxy.spec.routes | Where-Object { $null -ne $_ })

    $existing = @($routes | Where-Object { Test-RouteHasPrefix $_ $prefix })
    if ($existing.Count -gt 0) {
        if ($existing.Count -eq 1 -and (Test-IsA2ARoute $existing[0] $prefix) -and
            @($existing[0].services)[0].name -eq $Service) {
            Write-Step "HTTPProxy already routes '$prefix' to ${Service}:$A2APort. Nothing to do."
            return
        }
        Write-Host ($existing | ConvertTo-Json -Depth 20)
        Stop-WithError "HTTPProxy '$HttpProxyName' already has a different route for '$prefix'. The script did not change it. Run 'delete $AgentId' first if this route is stale."
    }

    # The same route that the RAM UI extension adds.
    $route = [ordered]@{
        conditions        = @(@{ prefix = $prefix })
        services          = @([ordered]@{ name = $Service; port = $A2APort })
        pathRewritePolicy = @{ replacePrefix = @([ordered]@{ prefix = $prefix; replacement = "/" }) }
    }

    # The "test" operation makes the patch fail if another client changed the
    # HTTPProxy after the read above.
    $operations = @([ordered]@{ op = "test"; path = "/metadata/resourceVersion"; value = $proxy.metadata.resourceVersion })
    if ($routes.Count -eq 0) {
        $operations += [ordered]@{ op = "add"; path = "/spec/routes"; value = @($route) }
    } else {
        $operations += [ordered]@{ op = "add"; path = "/spec/routes/-"; value = $route }
    }
    Invoke-HttpProxyPatch $operations
}

function Remove-HttpProxyRoute {
    $prefix = Get-RoutePath $AgentId
    $proxy = Get-HttpProxy
    $routes = @($proxy.spec.routes | Where-Object { $null -ne $_ })
    $indexes = @()
    for ($i = 0; $i -lt $routes.Count; $i++) {
        if (Test-RouteHasPrefix $routes[$i] $prefix) {
            if (-not (Test-IsA2ARoute $routes[$i] $prefix)) {
                Stop-WithError "The route for '$prefix' is not an A2A route. The script did not delete it."
            }
            $indexes += $i
        }
    }
    if ($indexes.Count -eq 0) {
        Write-Step "HTTPProxy '$HttpProxyName' has no route for '$prefix'. Nothing to do."
        return
    }
    # Remove the highest index first, so that each remaining index stays correct.
    $operations = @([ordered]@{ op = "test"; path = "/metadata/resourceVersion"; value = $proxy.metadata.resourceVersion })
    foreach ($index in ($indexes | Sort-Object -Descending)) {
        $operations += [ordered]@{ op = "remove"; path = "/spec/routes/$index" }
    }
    Invoke-HttpProxyPatch $operations
}

function Get-HttpProxyEndpoints {
    $proxy = Get-HttpProxy
    $root = "$BasePath/a2a/"
    foreach ($route in @($proxy.spec.routes)) {
        foreach ($condition in @($route.conditions)) {
            $prefix = $condition.prefix
            if (-not $prefix -or -not $prefix.StartsWith($root)) { continue }
            $id = $prefix.Substring($root.Length)
            if (-not $id -or $id.Contains("/")) { continue }
            [pscustomobject]@{ AgentId = $id; Service = @($route.services)[0].name }
        }
    }
}

# ---- ingress mode ----

function Get-IngressName { "$ResourcePrefix$AgentId" }

function Add-AgentIngress([string]$Service) {
    $prefix = Get-RoutePath $AgentId
    $path = $prefix + '(/|$)(.*)'
    $name = Get-IngressName

    $existing = Invoke-Kubectl get, ingress, $name, "-o", "json"
    if ($existing.Ok) {
        $ingress = $existing.Out | ConvertFrom-Json
        $same = $ingress.metadata.labels.$ManagedLabel -eq "true" -and
            $ingress.metadata.labels.$AgentLabel -eq $AgentId -and
            @($ingress.spec.rules | Where-Object {
                $_.host -eq $script:HostName -and @($_.http.paths | Where-Object {
                    $_.path -eq $path -and $_.backend.service.name -eq $Service -and
                    $_.backend.service.port.number -eq $A2APort
                }).Count -gt 0
            }).Count -gt 0
        if ($same) {
            Write-Step "Ingress '$name' already routes '$prefix' to ${Service}:$A2APort. Nothing to do."
            return
        }
        Stop-WithError "Ingress '$name' already exists with different routing. The script did not change it."
    }

    $spec = [ordered]@{
        rules = @(@{
            host = $script:HostName
            http = @{ paths = @([ordered]@{
                path     = $path
                pathType = "ImplementationSpecific"
                backend  = @{ service = @{ name = $Service; port = @{ number = $A2APort } } }
            }) }
        })
    }
    if ($IngressClass) { $spec.ingressClassName = $IngressClass }
    if ($TlsSecret) { $spec.tls = @(@{ hosts = @($script:HostName); secretName = $TlsSecret }) }

    $manifest = [ordered]@{
        apiVersion = "networking.k8s.io/v1"
        kind       = "Ingress"
        metadata   = [ordered]@{
            name        = $name
            namespace   = $Namespace
            labels      = @{
                $ManagedLabel                  = "true"
                $AgentLabel                    = $AgentId
                "app.kubernetes.io/managed-by" = "a2a-expose-example"
            }
            annotations = @{
                "nginx.ingress.kubernetes.io/rewrite-target" = '/$2'
                "nginx.ingress.kubernetes.io/use-regex"      = "true"
            }
        }
        spec       = $spec
    }

    $json = ConvertTo-Json -InputObject $manifest -Depth 20
    Write-Step "Ingress to create:"
    Write-Host $json
    $file = New-JsonFile $json
    try {
        Invoke-KubectlChange create, "-f", $file
    } finally {
        Remove-Item $file -ErrorAction SilentlyContinue
    }
}

function Remove-AgentIngress {
    $name = Get-IngressName
    $existing = Invoke-Kubectl get, ingress, $name, "-o", "json"
    if (-not $existing.Ok) {
        Write-Step "Ingress '$name' does not exist. Nothing to do."
        return
    }
    $ingress = $existing.Out | ConvertFrom-Json
    if ($ingress.metadata.labels.$ManagedLabel -ne "true" -or $ingress.metadata.labels.$AgentLabel -ne $AgentId) {
        Stop-WithError "Ingress '$name' is not an A2A Ingress for this agent. The script did not delete it."
    }
    Invoke-KubectlChange delete, ingress, $name
}

function Get-IngressEndpoints {
    $result = (Invoke-Kubectl get, ingress, "-l", "$ManagedLabel=true", "-o", "json" -Require).Out | ConvertFrom-Json
    foreach ($ingress in @($result.items)) {
        if ($null -eq $ingress) { continue }
        [pscustomobject]@{
            AgentId = $ingress.metadata.labels.$AgentLabel
            Service = @(@($ingress.spec.rules)[0].http.paths)[0].backend.service.name
        }
    }
}

# ---- Endpoint check ----

function Get-HttpStatus([string]$Uri) {
    $request = @{ Uri = $Uri; Method = "Get"; UseBasicParsing = $true; TimeoutSec = 10; ErrorAction = "Stop" }
    if ($Insecure) { $request.SkipCertificateCheck = $true }
    try {
        [int](Invoke-WebRequest @request).StatusCode
    } catch {
        $response = $_.Exception.Response
        if ($null -ne $response) { [int]$response.StatusCode } else { 0 }
    }
}

# An A2A server answers a GET on its root with HTTP 405 (Method Not Allowed).
# HTTP 404, gateway errors, and HTML pages mean that the route is not ready.
function Wait-Endpoint {
    if (-not $script:HostName) { Stop-WithError "The host name is unknown. Use -HostName." }
    if ($Insecure -and $PSVersionTable.PSVersion.Major -lt 6) {
        Stop-WithError "-Insecure requires PowerShell 7 or later."
    }
    $url = Get-EndpointUrl $AgentId
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    Write-Step "Waiting for $url (timeout ${TimeoutSeconds}s)..."
    $code = 0
    while ($true) {
        $code = Get-HttpStatus $url
        if ($code -eq 405) {
            $request = @{ Uri = "$url/.well-known/agent-card.json"; Method = "Get"; UseBasicParsing = $true; TimeoutSec = 10; ErrorAction = "Stop" }
            if ($Insecure) { $request.SkipCertificateCheck = $true }
            try {
                $card = Invoke-RestMethod @request
                if ($card -is [System.Management.Automation.PSCustomObject]) {
                    Write-Step "Endpoint is ready. Agent card:"
                    $card | ConvertTo-Json -Depth 20
                    return
                }
            } catch {
                # The card is not available yet. Try again.
            }
        }
        if ((Get-Date) -ge $deadline) {
            Stop-WithError "The endpoint did not become ready in ${TimeoutSeconds}s (last HTTP status: $code)."
        }
        Start-Sleep -Seconds 3
    }
}

# ---- Commands ----

switch ($Command) {
    "agents" {
        Get-ReadyServices "" | Format-Table -AutoSize
    }
    "list" {
        Resolve-Routing
        Resolve-HostName
        $endpoints = if ($Mode -eq "httpproxy") { Get-HttpProxyEndpoints } else { Get-IngressEndpoints }
        $endpoints | ForEach-Object {
            [pscustomobject]@{ AgentId = $_.AgentId; Service = $_.Service; Url = (Get-EndpointUrl $_.AgentId) }
        } | Format-Table -AutoSize
    }
    "expose" {
        Assert-AgentId
        Resolve-Routing
        Resolve-HostName
        if ($Mode -eq "ingress" -and -not $HostName) { Stop-WithError "The ingress mode requires -HostName." }
        if ($Mode -eq "ingress") { Assert-IngressNotContour }
        if ($Mode -eq "ingress" -and $HostName -cnotmatch '^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$') {
            Stop-WithError "Host '$HostName' is not a valid Ingress host name. Use only the DNS name, for example ram.example.com (no port)."
        }
        Write-Step "Looking for the production A2A Service of agent '$AgentId' in namespace '$Namespace'..."
        $service = Get-AgentService
        Write-Step "Found Service: ${service}:$A2APort"
        if ($Mode -eq "httpproxy") { Add-HttpProxyRoute $service } else { Add-AgentIngress $service }
        if ($DryRun) {
            Write-Step "Dry run: the server validated the change. Nothing was changed."
            Write-Step "A2A endpoint after the change: $(Get-EndpointUrl $AgentId)"
            exit 0
        }
        Write-Step "A2A endpoint: $(Get-EndpointUrl $AgentId)"
        Write-Step "Agent card:   $(Get-EndpointUrl $AgentId)/.well-known/agent-card.json"
        if ($Wait) { Wait-Endpoint }
    }
    "delete" {
        Assert-AgentId
        Resolve-Routing
        if ($Mode -eq "httpproxy") { Remove-HttpProxyRoute } else { Remove-AgentIngress }
        if ($DryRun -and $script:ChangeSent) { Write-Step "Dry run: the server validated the change. Nothing was changed." }
    }
    "wait" {
        Assert-AgentId
        Resolve-Routing
        Resolve-HostName
        Wait-Endpoint
    }
}
