#Requires -Version 7.4

function ConvertTo-AzFoundryAnthropicRequest {
    <#
    .SYNOPSIS
        Builds the body of an Anthropic Messages API request from a chat completions request.
    .DESCRIPTION
        Maps the options built by Invoke-AzFoundryChat:

          max_tokens         required by the API: $script:AzFoundryAnthropicMaxTokens when it is not given
          stop               stop_sequences
          response_format    output_config.format for a JSON schema; 'text' is the default and is left out
          tools              { name, description, input_schema }
          tool_choice        auto, none, any (for required), or { type = 'tool'; name }
          stream             stream (the usage is always in the stream)

        temperature, top_p, seed and the json_object format do not exist in this API version. They are a
        terminating error (AzFoundryParameterNotSupported), so that a setting is never dropped silently.
    .PARAMETER Model
        Deployment name.
    .PARAMETER Conversation
        The messages (ConvertTo-AzFoundryAnthropicMessage).
    .PARAMETER Option
        The other fields of the chat completions request.
    .EXAMPLE
        $body = ConvertTo-AzFoundryAnthropicRequest -Model 'claude-haiku-5-5' -Conversation $messages -Option $options
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [string]$Model,

        [Parameter(Mandatory)]
        [object[]]$Conversation,

        [System.Collections.IDictionary]$Option = @{}
    )

    $unsupported = @(
        if ($Option.Contains('temperature')) { '-Temperature' }
        if ($Option.Contains('top_p')) { '-TopP' }
        if ($Option.Contains('seed')) { '-Seed' }
        if ($Option.Contains('response_format') -and $Option['response_format']['type'] -notin 'text', 'json_schema') {
            "-ResponseFormat $($Option['response_format']['type'])"
        }
    )
    if ($unsupported.Count -gt 0) {
        $PSCmdlet.ThrowTerminatingError((New-AzFoundryErrorRecord `
                    -Message "The Anthropic Messages API ($Model) does not support $($unsupported -join ', ')." `
                    -ErrorId 'AzFoundryParameterNotSupported' -Category InvalidArgument -TargetObject $Model `
                    -ExceptionType ([System.ArgumentException]) `
                    -RecommendedAction ('Remove it and guide the model from the prompt. For JSON output, pass a ' +
                    'JSON schema to -ResponseFormat.')))
    }

    $converted = ConvertTo-AzFoundryAnthropicMessage -InputObject $Conversation
    $body = [ordered]@{
        model      = $Model
        max_tokens = $Option['max_tokens'] ?? $script:AzFoundryAnthropicMaxTokens
    }
    if ($converted.System) {
        $body['system'] = $converted.System
    }
    $body['messages'] = $converted.Messages

    if ($Option.Contains('stop')) {
        $body['stop_sequences'] = $Option['stop']
    }
    if ($Option.Contains('response_format') -and $Option['response_format']['type'] -eq 'json_schema') {
        $definition = $Option['response_format']['json_schema'] ?? $Option['response_format']
        $body['output_config'] = @{ format = [ordered]@{ type = 'json_schema'; schema = $definition['schema'] } }
    }
    if ($Option.Contains('tools')) {
        $body['tools'] = @(
            foreach ($tool in $Option['tools']) {
                $function = $tool['function']
                $entry = [ordered]@{ name = $function['name'] }
                if ($function['description']) {
                    $entry['description'] = $function['description']
                }
                $entry['input_schema'] = $function['parameters'] ?? [ordered]@{ type = 'object'; properties = @{} }
                if ($null -ne $function['strict']) {
                    $entry['strict'] = $function['strict']
                }
                $entry
            }
        )
    }
    if ($Option.Contains('tool_choice')) {
        $choice = $Option['tool_choice']
        $body['tool_choice'] = if ($choice -is [System.Collections.IDictionary]) {
            [ordered]@{ type = 'tool'; name = $choice['function']['name'] }
        } elseif ($choice -eq 'required') {
            @{ type = 'any' }
        } else {
            @{ type = [string]$choice }
        }
    }
    if ($Option['stream']) {
        $body['stream'] = $true
    }
    $body
}
