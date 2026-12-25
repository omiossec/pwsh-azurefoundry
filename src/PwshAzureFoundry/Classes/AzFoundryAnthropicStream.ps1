#Requires -Version 7.4

# Aggregates the events of a streamed Anthropic message (Invoke-AzFoundryChat -Stream with a Claude model).
#
# Add() takes one parsed event and returns the PwshAzureFoundry.ChatChunk objects to emit: one per text delta,
# and one with the finish reason. Thinking and tool input deltas are not emitted; they are accumulated by block.
# ToMessage() returns the aggregated message in the shape of a non-streamed response, so the final ChatResult is
# built by the same mapping (ConvertTo-AzFoundryAnthropicChatResult).
class AzFoundryAnthropicStream {
    [string] $FinishReason
    [int] $ChunkCount

    hidden [string] $Id
    hidden [string] $Model
    hidden [string] $StopReason
    hidden [System.Collections.Specialized.OrderedDictionary] $Usage = [ordered]@{}
    hidden [System.Collections.Generic.SortedDictionary[int, hashtable]] $Blocks =
    [System.Collections.Generic.SortedDictionary[int, hashtable]]::new()

    # Maps an Anthropic stop_reason to the finish reason of the chat completions API. Others are kept as given.
    static [string] ToFinishReason([string]$stopReason) {
        $map = @{
            end_turn                      = 'stop'
            stop_sequence                 = 'stop'
            max_tokens                    = 'length'
            model_context_window_exceeded = 'length'
            tool_use                      = 'tool_calls'
            refusal                       = 'content_filter'
        }
        if ($map.ContainsKey($stopReason)) {
            return $map[$stopReason]
        }
        return $stopReason
    }

    [object[]] Add([object]$streamEvent) {
        if ($null -eq $streamEvent) {
            return @()
        }
        $this.ChunkCount++

        switch ($streamEvent.type) {
            'message_start' {
                $this.Id = [string]$streamEvent.message.id
                $this.Model = [string]$streamEvent.message.model
                $this.MergeUsage($streamEvent.message.usage)
            }
            'content_block_start' {
                $fields = [ordered]@{}
                foreach ($property in $streamEvent.content_block.PSObject.Properties) {
                    $fields[$property.Name] = $property.Value
                }
                $this.Blocks[[int]$streamEvent.index] = @{ Fields = $fields; Deltas = @{} }
            }
            'content_block_delta' {
                return $this.AddDelta([int]$streamEvent.index, $streamEvent.delta)
            }
            'message_delta' {
                $this.MergeUsage($streamEvent.usage)
                if ($streamEvent.delta.stop_reason) {
                    $this.StopReason = [string]$streamEvent.delta.stop_reason
                    $this.FinishReason = [AzFoundryAnthropicStream]::ToFinishReason($this.StopReason)
                    return @($this.NewChunk($null, $this.FinishReason))
                }
            }
        }
        return @()
    }

    hidden [object[]] AddDelta([int]$index, [object]$delta) {
        # Delta type -> the field of the delta, which is also the block field it extends (except partial_json).
        $names = @{
            text_delta       = 'text'
            thinking_delta   = 'thinking'
            signature_delta  = 'signature'
            input_json_delta = 'partial_json'
        }
        $name = $names[[string]$delta.type]
        if (-not $name -or -not $this.Blocks.ContainsKey($index)) {
            return @()
        }
        $value = [string]$delta.$name
        $deltas = $this.Blocks[$index].Deltas
        if (-not $deltas.ContainsKey($name)) {
            $deltas[$name] = [System.Text.StringBuilder]::new()
        }
        [void]$deltas[$name].Append($value)

        if ($name -eq 'text' -and $value) {
            return @($this.NewChunk($value, $null))
        }
        return @()
    }

    hidden [void] MergeUsage([object]$values) {
        if ($null -eq $values) {
            return
        }
        foreach ($property in $values.PSObject.Properties) {
            if ($null -ne $property.Value) {
                $this.Usage[$property.Name] = $property.Value
            }
        }
    }

    hidden [pscustomobject] NewChunk([object]$content, [object]$finish) {
        return [pscustomobject]@{
            PSTypeName   = 'PwshAzureFoundry.ChatChunk'
            Content      = $content
            FinishReason = $finish
            Index        = 0
        }
    }

    [pscustomobject] ToMessage() {
        $content = foreach ($block in $this.Blocks.Values) {
            $fields = [ordered]@{}
            foreach ($key in $block.Fields.Keys) {
                $fields[$key] = $block.Fields[$key]
            }
            foreach ($name in $block.Deltas.Keys) {
                $text = $block.Deltas[$name].ToString()
                if ($name -ne 'partial_json') {
                    $fields[$name] = [string]$fields[$name] + $text
                } elseif ($text) {
                    try {
                        $fields['input'] = ConvertFrom-Json -InputObject $text -Depth 100 -ErrorAction Stop
                    } catch {
                        # Cut off by max_tokens: the text is kept, and ends up in ToolCall.ArgumentsJson.
                        $fields['input'] = $text
                    }
                }
            }
            [pscustomobject]$fields
        }
        return [pscustomobject]@{
            id          = $this.Id
            type        = 'message'
            role        = 'assistant'
            model       = $this.Model
            content     = @($content)
            stop_reason = $this.StopReason
            usage       = [pscustomobject]$this.Usage
        }
    }
}
