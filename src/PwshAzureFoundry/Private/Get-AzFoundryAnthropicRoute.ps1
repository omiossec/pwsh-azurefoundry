#Requires -Version 7.4

function Get-AzFoundryAnthropicRoute {
    <#
    .SYNOPSIS
        Returns the parameters to call the Anthropic Messages API of a Foundry resource.
    .DESCRIPTION
        Returns a hashtable to splat to Invoke-AzFoundryRequest or Invoke-AzFoundryStreamRequest: Connection, Path,
        AdditionalHeader (anthropic-version) and AuthOption (key header and token scope of this route).

        The route is documented on '<name>.services.ai.azure.com' only, so another Azure host form of the same
        resource is replaced by that one. Custom hosts are kept.
    .PARAMETER Connection
        Resolved connection (Resolve-AzFoundryConnection).
    .EXAMPLE
        $route = Get-AzFoundryAnthropicRoute -Connection $connection
        Invoke-AzFoundryRequest @route -Body $body
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AzFoundryConnection]$Connection
    )

    $target = $Connection.Clone()
    $target.Endpoint = ConvertTo-AzFoundryEndpoint -Endpoint $Connection.Endpoint -HostForm Foundry
    @{
        Connection       = $target
        Path             = '/anthropic/v1/messages'
        AdditionalHeader = @{ 'anthropic-version' = $script:AzFoundryAnthropicVersion }
        AuthOption       = @{
            KeyHeader  = $script:AzFoundryAnthropicKeyHeader
            TokenScope = $script:AzFoundryAnthropicTokenScope
        }
    }
}
