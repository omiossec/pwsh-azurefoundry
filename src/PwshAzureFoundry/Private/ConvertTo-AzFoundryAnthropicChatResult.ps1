#Requires -Version 7.4

function ConvertTo-AzFoundryAnthropicChatResult {
    <#
    .SYNOPSIS
        Converts an Anthropic Messages API response to a PwshAzureFoundry.ChatResult object.
    .DESCRIPTION
        Rewrites the response in the shape of a chat completion and maps it with ConvertTo-AzFoundryChatResult,
        so Claude models give the same object as the others:

          Content         the text blocks, joined (thinking blocks are left out)
          ToolCalls       the tool_use blocks
          FinishReason    end_turn, stop_sequence -> stop; max_tokens -> length; tool_use -> tool_calls;
                          refusal -> content_filter; others as given
          Usage           PromptTokens includes the tokens read from and written to the prompt cache
          Created         $null (the API does not return it)
          Message         also keeps the original blocks (ContentBlocks): a thinking block must go back
                          unchanged in the next request
          Raw             the Anthropic response
    .PARAMETER Response
        Parsed response of POST /anthropic/v1/messages.
    .PARAMETER Headers
        Response headers, for the rate-limit information.
    .EXAMPLE
        ConvertTo-AzFoundryAnthropicChatResult -Response $response.Content -Headers $response.Headers
    #>
    [CmdletBinding()]
    [OutputType('PwshAzureFoundry.ChatResult')]
    param(
        [Parameter(Mandatory)]
        [psobject]$Response,

        [AllowNull()]
        [System.Collections.IDictionary]$Headers
    )

    $blocks = @($Response.content | Where-Object { $null -ne $_ })
    $textBlocks = @($blocks | Where-Object { $_.type -eq 'text' })
    $toolBlocks = @($blocks | Where-Object { $_.type -eq 'tool_use' })

    $message = [ordered]@{
        role    = 'assistant'
        content = if ($textBlocks.Count -gt 0) { @($textBlocks.text) -join '' }
    }
    if ($toolBlocks.Count -gt 0) {
        $message['tool_calls'] = @(
            foreach ($block in $toolBlocks) {
                $arguments = if ($block.input -is [string]) {
                    $block.input
                } else {
                    ConvertTo-Json -InputObject $block.input -Depth 100 -Compress
                }
                [pscustomobject]@{
                    id       = $block.id
                    type     = 'function'
                    function = [pscustomobject]@{ name = $block.name; arguments = $arguments }
                }
            }
        )
    }

    $usage = $null
    if ($Response.usage) {
        $prompt = [long]$Response.usage.input_tokens + [long]$Response.usage.cache_creation_input_tokens +
        [long]$Response.usage.cache_read_input_tokens
        $completion = [long]$Response.usage.output_tokens
        $usage = [pscustomobject]@{
            prompt_tokens     = $prompt
            completion_tokens = $completion
            total_tokens      = $prompt + $completion
        }
    }

    $completionResponse = [pscustomobject]@{
        id      = $Response.id
        model   = $Response.model
        choices = @(
            [pscustomobject]@{
                index         = 0
                message       = [pscustomobject]$message
                finish_reason = [AzFoundryAnthropicStream]::ToFinishReason([string]$Response.stop_reason)
            }
        )
        usage   = $usage
    }

    $result = ConvertTo-AzFoundryChatResult -Response $completionResponse -Headers $Headers
    $result.Raw = $Response
    # A tool input cut off by max_tokens is text, which the service rejects: rebuild that message without blocks.
    if ($blocks.Count -gt 0 -and -not ($toolBlocks | Where-Object { $_.input -is [string] })) {
        $result.Message.ContentBlocks = $blocks
    }
    $result
}
