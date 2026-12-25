#Requires -Version 7.4

function ConvertTo-AzFoundryAnthropicMessage {
    <#
    .SYNOPSIS
        Converts the -Message input of Invoke-AzFoundryChat to the messages of the Anthropic Messages API.
    .DESCRIPTION
        Accepts the same items as ConvertTo-AzFoundryRequestMessage, and returns { System; Messages }:

          system at the start       joined into System (the top-level 'system' field)
          system later on           kept in place (accepted by recent Claude models only)
          assistant                 the original blocks (ContentBlocks) when the message came from a Claude model
                                    and its Content was not edited; otherwise a text block and tool_use blocks
          tool                      a tool_result block; consecutive answers go into one user message
          content given as a list   sent as-is (Anthropic content blocks)
    .PARAMETER InputObject
        The messages.
    .EXAMPLE
        $converted = ConvertTo-AzFoundryAnthropicMessage -InputObject $Message
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$InputObject
    )

    $system = [System.Collections.Generic.List[string]]::new()
    $messages = [System.Collections.Generic.List[object]]::new()
    $toolResults = $null

    foreach ($item in $InputObject) {
        $wire = ConvertTo-AzFoundryRequestMessage -InputObject @(, $item)
        $role = [string]$wire['role']
        $content = $wire['content']

        if ($role -eq 'tool') {
            if ($null -eq $toolResults) {
                $toolResults = [System.Collections.Generic.List[object]]::new()
                $messages.Add([ordered]@{ role = 'user'; content = $toolResults })
            }
            $toolResults.Add([ordered]@{
                    type        = 'tool_result'
                    tool_use_id = [string]$wire['tool_call_id']
                    content     = $content
                })
            continue
        }
        $toolResults = $null

        if ($role -eq 'system' -and $messages.Count -eq 0 -and $content -is [string]) {
            $system.Add($content)
            continue
        }

        if ($role -ne 'assistant' -or ($null -ne $content -and $content -isnot [string])) {
            $messages.Add([ordered]@{ role = $role; content = $content })
            continue
        }

        $blocks = @()
        if ($item -isnot [System.Collections.IDictionary] -and $item.PSObject.Properties['ContentBlocks']) {
            $blocks = @($item.ContentBlocks | Where-Object { $null -ne $_ })
            $text = @($blocks | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.text }) -join ''
            if ($text -cne [string]$content) {
                $blocks = @()
            }
        }
        if ($blocks.Count -eq 0) {
            $blocks = @(
                if ($content) {
                    [ordered]@{ type = 'text'; text = $content }
                }
                foreach ($call in $wire['tool_calls']) {
                    if ($null -eq $call) {
                        continue
                    }
                    $arguments = @{}
                    if ($call.function.arguments) {
                        try {
                            $arguments = ConvertFrom-Json -InputObject $call.function.arguments -AsHashtable `
                                -Depth 100 -ErrorAction Stop
                        } catch {
                            Write-Warning "The arguments of tool call '$($call.id)' are not valid JSON; sent empty."
                        }
                    }
                    [ordered]@{
                        type  = 'tool_use'
                        id    = [string]$call.id
                        name  = [string]$call.function.name
                        input = $arguments
                    }
                }
            )
        }
        $messages.Add([ordered]@{ role = 'assistant'; content = $blocks })
    }

    [pscustomobject]@{
        System   = $system -join "`n`n"
        Messages = $messages.ToArray()
    }
}
