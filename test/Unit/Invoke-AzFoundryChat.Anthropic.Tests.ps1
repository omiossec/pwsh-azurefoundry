#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Invoke-AzFoundryChat with Claude deployments (Anthropic Messages API). The HTTP layer is mocked.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-TestModule

    $script:testKey = 'claude-SECRET-key-0123456789'
    $script:weather = New-AzFoundryTool -Name 'get_weather' -Description 'Current weather' -Parameter @{
        type = 'object'; properties = @{ city = @{ type = 'string' } }; required = @('city')
    }

    function Get-LastBody { ConvertFrom-Json $global:AzFoundryTestCalls[-1].Body -AsHashtable -Depth 50 }
    function Get-LastJson([string]$Field) { ConvertTo-TestCanonicalJson (Get-LastBody)[$Field] }
}

AfterAll {
    Remove-Variable -Name AzFoundryTestCalls, AzFoundryTestReply -Scope Global -ErrorAction Ignore
    InModuleScope PwshAzureFoundry { $script:AzFoundryConnection = $null }
}

Describe 'Invoke-AzFoundryChat with a Claude deployment' {
    BeforeEach {
        $global:AzFoundryTestCalls = [System.Collections.Generic.List[object]]::new()
        $global:AzFoundryTestReply = New-TestResponse -Content (Get-TestFixture 'synthetic-anthropic-message.json')
        Connect-AzFoundry -Endpoint 'https://lab.services.ai.azure.com' -ApiKey (New-TestSecureString $testKey)
        Mock Send-AzFoundryHttpRequest -ModuleName PwshAzureFoundry {
            $global:AzFoundryTestCalls.Add([pscustomobject]@{ Uri = [string]$Uri; Headers = $Headers; Body = $Body })
            $global:AzFoundryTestReply
        }
    }

    Context 'route' {
        It 'calls <Path> for -Model <Model> -Api <Api>' -ForEach @(
            @{ Model = 'claude-haiku-5-5'; Api = 'Auto'; Path = '/anthropic/v1/messages' }
            @{ Model = 'My-Claude'; Api = 'Auto'; Path = '/anthropic/v1/messages' }
            @{ Model = 'travel'; Api = 'Messages'; Path = '/anthropic/v1/messages' }
            @{ Model = 'Mistral-Large-3'; Api = 'Auto'; Path = '/openai/v1/chat/completions' }
            @{ Model = 'claude-haiku-5-5'; Api = 'ChatCompletions'; Path = '/openai/v1/chat/completions' }
        ) {
            $null = Invoke-AzFoundryChat -Model $Model -Api $Api -Prompt 'hi'
            $global:AzFoundryTestCalls[-1].Uri | Should -Be "https://lab.services.ai.azure.com$Path"
        }

        It 'picks the API for each piped deployment' {
            $null = [pscustomobject]@{ Name = 'gpt-4o' }, [pscustomobject]@{ Name = 'claude-haiku-5-5' } |
                Invoke-AzFoundryChat -Prompt 'hi'
            $global:AzFoundryTestCalls.Uri | Should -Be @(
                'https://lab.services.ai.azure.com/openai/v1/chat/completions'
                'https://lab.services.ai.azure.com/anthropic/v1/messages')
        }

        It 'sends the key and anthropic-version, on the services.ai.azure.com host' {
            Connect-AzFoundry -Endpoint 'https://lab.openai.azure.com' -ApiKey (New-TestSecureString $testKey)
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi'
            $call = $global:AzFoundryTestCalls[-1]
            $call.Uri | Should -Be 'https://lab.services.ai.azure.com/anthropic/v1/messages'
            # api-key gets a 401 on this route.
            $call.Headers['x-api-key'] | Should -Be $testKey
            $call.Headers.ContainsKey('api-key') | Should -BeFalse
            $call.Headers['anthropic-version'] | Should -Be '2026-10-21'
            (Get-AzFoundryConnection).Endpoint | Should -Be 'https://lab.openai.azure.com'
        }
    }

    Context 'authentication' {
        It 'uses the scope <Resource> for <Model> with Entra ID' -ForEach @(
            @{ Model = 'claude-haiku-5-5'; Resource = 'https://ai.azure.com' }
            @{ Model = 'Mistral-Large-3'; Resource = 'https://cognitiveservices.azure.com' }
        ) {
            InModuleScope PwshAzureFoundry {
                $script:AzFoundryConnection = [AzFoundryConnection]::new('https://lab.services.ai.azure.com', 'EntraId')
            }
            Mock Get-AzFoundryAccessToken -ModuleName PwshAzureFoundry {
                [pscustomobject]@{ Token = ConvertTo-SecureString "token-for-$ResourceUrl" -AsPlainText -Force }
            }
            $null = Invoke-AzFoundryChat -Model $Model -Prompt 'hi'
            $global:AzFoundryTestCalls[-1].Headers['Authorization'] | Should -Be "Bearer token-for-$Resource"
        }

        It 'keeps the api-key header for other models' {
            $null = Invoke-AzFoundryChat -Model 'Mistral-Large-3' -Prompt 'hi'
            $global:AzFoundryTestCalls[-1].Headers['api-key'] | Should -Be $testKey
            $global:AzFoundryTestCalls[-1].Headers.ContainsKey('x-api-key') | Should -BeFalse
        }

        It 'passes the authentication options to a streamed request' {
            Mock Invoke-AzFoundryStreamRequest -ModuleName PwshAzureFoundry {
                $global:AzFoundryTestCalls.Add($AuthOption)
            }
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Stream
            $global:AzFoundryTestCalls[-1].KeyHeader | Should -Be 'x-api-key'
        }

        It 'masks the x-api-key header in -Debug and -Verbose output' {
            # Mocked one level lower, so that the real sender writes its log.
            $output = InModuleScope PwshAzureFoundry -Parameters @{ Key = $testKey } {
                param($Key)
                Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200; Headers = @{}; Content = "echo $Key" } }
                $send = Get-Command Send-AzFoundryHttpRequest -CommandType Function
                & $send.ScriptBlock -Uri 'https://lab.services.ai.azure.com/x' -Method POST -Body "{}" `
                    -Headers @{ 'x-api-key' = $Key } -Verbose -Debug 4>&1 5>&1 |
                    Where-Object { $_ -is [System.Management.Automation.InformationalRecord] }
            }
            ($output | Out-String) | Should -Match 'x-api-key: \*\*\*'
            ($output | Out-String) | Should -Not -Match ([regex]::Escape($testKey))
        }
    }

    Context 'request body' {
        It 'sends model, max_tokens and messages for a prompt' {
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi'
            ConvertTo-TestCanonicalJson $global:AzFoundryTestCalls[-1].Body | Should -Be (
                '{"max_tokens":16000,"messages":[{"content":"hi","role":"user"}],"model":"claude-haiku-5-5"}')
        }

        It 'maps -SystemPrompt, a leading system message, -MaxTokens, -Stop and -ExtraBody' {
            $messages = @{ role = 'system'; content = 'B' }, @{ role = 'user'; content = 'hi' }
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message $messages -SystemPrompt 'A' -MaxTokens 50 `
                -Stop 'END' -ExtraBody @{ output_config = @{ effort = 'low' } }
            $body = Get-LastBody
            $body.system | Should -Be "A`n`nB"
            $body.messages.Count | Should -Be 1
            $body.max_tokens | Should -Be 50
            $global:AzFoundryTestCalls[-1].Body | Should -BeLike '*"stop_sequences":`["END"`]*'
            $body.output_config.effort | Should -Be 'low'
            $body.ContainsKey('stop') | Should -BeFalse
        }

        It 'maps a JSON schema (<Case>) to output_config' -ForEach @(
            @{ Case = 'definition'; Value = @{ name = 'c'; schema = @{ type = 'object' } } }
            @{ Case = 'wire'; Value = @{ type = 'json_schema'; json_schema = @{ name = 'c'; schema = @{ type = 'object' } } } }
        ) {
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -ResponseFormat $Value
            Get-LastJson 'output_config' | Should -Be '{"format":{"schema":{"type":"object"},"type":"json_schema"}}'
        }

        It 'refuses <Name> before any request' -ForEach @(
            @{ Name = '-Temperature'; Splat = @{ Temperature = 0.5 } }
            @{ Name = '-TopP'; Splat = @{ TopP = 0.5 } }
            @{ Name = '-Seed'; Splat = @{ Seed = 1 } }
            @{ Name = '-ResponseFormat json_object'; Splat = @{ ResponseFormat = 'json_object' } }
        ) {
            $err = { Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' @Splat } | Should -Throw -PassThru
            $err.FullyQualifiedErrorId | Should -Be 'AzFoundryParameterNotSupported,Invoke-AzFoundryChat'
            $err.Exception.Message | Should -BeLike "*$Name*"
            $global:AzFoundryTestCalls.Count | Should -Be 0
        }

        It 'maps the tools and -ToolChoice <Choice>' -ForEach @(
            @{ Choice = 'auto'; Expected = '{"type":"auto"}' }
            @{ Choice = 'none'; Expected = '{"type":"none"}' }
            @{ Choice = 'required'; Expected = '{"type":"any"}' }
            @{ Choice = 'get_weather'; Expected = '{"name":"get_weather","type":"tool"}' }
        ) {
            $time = New-AzFoundryTool -Name 'get_time' -Description 'Time'
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Tool $weather, $time -ToolChoice $Choice
            Get-LastJson 'tool_choice' | Should -Be $Expected
            $tools = (Get-LastBody).tools
            $tools[0].name | Should -Be 'get_weather'
            $tools[0].input_schema.required | Should -Be @('city')
            $tools[1].input_schema.type | Should -Be 'object'
        }
    }

    Context 'output' {
        It 'outputs the same ChatResult as other models' {
            $result = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi'
            $result.PSTypeNames | Should -Contain 'PwshAzureFoundry.ChatResult'
            $result.Content | Should -Be 'See the Eiffel Tower.'
            $result.FinishReason | Should -Be 'stop'
            $result.Usage.PromptTokens | Should -Be 15
            $result.Usage.TotalTokens | Should -Be 35
            $result.Created | Should -BeNullOrEmpty
            $result.Raw.stop_reason | Should -Be 'end_turn'
        }

        It 'outputs the Anthropic response with -Raw' {
            (Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Raw).content[0].type | Should -Be 'thinking'
        }

        It 'maps stop_reason <Reason> to <Expected>' -ForEach @(
            @{ Reason = 'max_tokens'; Expected = 'length' }
            @{ Reason = 'refusal'; Expected = 'content_filter' }
            @{ Reason = 'pause_turn'; Expected = 'pause_turn' }
        ) {
            $json = '{"id":"m","type":"message","model":"c","content":[],"stop_reason":"' + $Reason + '"}'
            $global:AzFoundryTestReply = New-TestResponse -Content $json
            $result = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi'
            $result.FinishReason | Should -Be $Expected
            $result.Content | Should -BeNullOrEmpty
        }
    }

    Context 'conversation' {
        It 'sends the thinking blocks back unchanged, and one user message for all tool answers' {
            $global:AzFoundryTestReply = New-TestResponse -Content (Get-TestFixture 'synthetic-anthropic-tooluse.json')
            $history = [System.Collections.Generic.List[object]]@(New-AzFoundryMessage -Role user -Content 'Umbrella?')
            $result = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message $history -Tool $weather
            $result.FinishReason | Should -Be 'tool_calls'
            $result.ToolCalls.Name | Should -Be @('get_weather', 'get_time')
            $result.ToolCalls[0].Arguments.city | Should -Be 'Paris'
            $result.ToolCalls[1].ArgumentsJson | Should -Be '{}'

            $history.Add($result.Message)
            foreach ($call in $result.ToolCalls) {
                $history.Add((New-AzFoundryMessage -Role tool -ToolCallId $call.Id -Content 'ok'))
            }
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message $history -Tool $weather

            $messages = (Get-LastBody).messages
            $messages.role | Should -Be @('user', 'assistant', 'user')
            $sent = ConvertTo-TestCanonicalJson $messages[1].content
            $sent | Should -Be (ConvertTo-TestCanonicalJson $result.Raw.content)
            ConvertTo-TestCanonicalJson $messages[2].content | Should -Be (
                '[{"content":"ok","tool_use_id":"toolu_1","type":"tool_result"},' +
                '{"content":"ok","tool_use_id":"toolu_2","type":"tool_result"}]')
        }

        It 'keeps the blocks of a history saved as JSON' {
            $message = (Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi').Message
            $saved = $message | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message $saved, @{ role = 'user'; content = 'more' }
            (Get-LastBody).messages[0].content.type | Should -Be @('thinking', 'text', 'text')
        }

        It 'uses the edited Content of an answer instead of its blocks' {
            $message = (Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi').Message
            $message.Content = 'Edited.'
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message $message, @{ role = 'user'; content = 'more' }
            $global:AzFoundryTestCalls[-1].Body |
                Should -BeLike '*"content":`[{"type":"text","text":"Edited."}`]*'
        }

        It 'converts the tool calls of another model' {
            $wire = @{
                role = 'assistant'; content = 'Checking.'
                tool_calls = @(@{ id = 'c1'; type = 'function'; function = @{ name = 'f'; arguments = '{"a":[1]}' } })
            }
            $answer = @{ role = 'tool'; tool_call_id = 'c1'; content = 'ok' }
            $null = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Message @{ role = 'user'; content = 'q' }, $wire, $answer
            ConvertTo-TestCanonicalJson (Get-LastBody).messages[1].content | Should -Be (
                '[{"text":"Checking.","type":"text"},{"id":"c1","input":{"a":[1]},"name":"f","type":"tool_use"}]')
        }

        It 'never sends Claude blocks to a chat completions model' {
            $message = (Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi').Message
            $null = Invoke-AzFoundryChat -Model 'Mistral-Large-3' -Message $message
            ConvertTo-TestCanonicalJson (Get-LastBody).messages[0] |
                Should -Be '{"content":"See the Eiffel Tower.","role":"assistant"}'
        }
    }

    Context 'streaming' {
        BeforeEach {
            $global:AzFoundryTestReply = @(Get-TestStreamChunk 'synthetic-anthropic-stream.txt')
            Mock Invoke-AzFoundryStreamRequest -ModuleName PwshAzureFoundry {
                $global:AzFoundryTestCalls.Add([pscustomobject]@{
                        Path = $Path; Headers = $AdditionalHeader; Body = (ConvertTo-Json $Body -Depth 20)
                    })
                $global:AzFoundryTestReply
            }
        }

        It 'emits text chunks, then the aggregated result with -PassThru' {
            $output = @(Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Stream -PassThru -Tool $weather)
            $global:AzFoundryTestCalls[-1].Path | Should -Be '/anthropic/v1/messages'
            $global:AzFoundryTestCalls[-1].Headers['anthropic-version'] | Should -Be '2026-10-21'
            (Get-LastBody).stream | Should -BeTrue
            (Get-LastBody).ContainsKey('stream_options') | Should -BeFalse

            $output.Count | Should -Be 4
            $output[0..1].Content | Should -Be @('Let me ', 'check.')
            $output[2].FinishReason | Should -Be 'tool_calls'
            $result = $output[3]
            $result.Content | Should -Be 'Let me check.'
            $result.ToolCalls[0].Arguments.city | Should -Be 'Paris'
            $result.Usage.TotalTokens | Should -Be 40
            $result.Message.ContentBlocks[0].signature | Should -Be 'c2lnbmF0dXJl'
            $result.Message.ContentBlocks[2].input.city | Should -Be 'Paris'
        }

        It 'emits the raw events with -Raw' {
            $output = @(Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Stream -Raw)
            $output[0].type | Should -Be 'message_start'
        }

        It 'keeps the text of a tool input cut off by max_tokens' {
            # Only input_json_delta events have delta.partial_json: build.ps1 runs the tests in strict mode
            $global:AzFoundryTestReply = @($global:AzFoundryTestReply | Where-Object {
                    $_.type -ne 'content_block_delta' -or $_.delta.type -ne 'input_json_delta' -or
                    $_.delta.partial_json -ne '"Paris"}'
                })
            $result = @(Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Stream -PassThru 3>$null)[-1]
            $result.ToolCalls[0].ArgumentsJson | Should -Be '{"city":'
            $result.Message.ContentBlocks | Should -BeNullOrEmpty
        }
    }

    Context 'errors' {
        It 'hints at -Api Messages when chat completions is not supported' {
            $global:AzFoundryTestReply = New-TestResponse -StatusCode 404 -Content (
                '{"error":{"code":"api_not_supported","message":"Requested API is currently not supported"}}')
            $err = { Invoke-AzFoundryChat -Model 'travel' -Prompt 'hi' } | Should -Throw -PassThru
            $err.FullyQualifiedErrorId | Should -Be 'AzFoundry.api_not_supported,Invoke-AzFoundryChat'
            $err.ErrorDetails.RecommendedAction | Should -BeLike "*'travel'*-Api Messages*"
        }

        It 'maps an Anthropic error, with a hint for a forced tool' {
            $global:AzFoundryTestReply = New-TestResponse -StatusCode 400 -Content (
                '{"type":"error","error":{"type":"invalid_request_error","message":"tool_choice: not supported"}}')
            $err = { Invoke-AzFoundryChat -Model 'claude-opus-5-5' -Prompt 'hi' -Tool $weather -ToolChoice required } |
                Should -Throw -PassThru
            $err.FullyQualifiedErrorId | Should -Be 'AzFoundry.invalid_request_error,Invoke-AzFoundryChat'
            $err.CategoryInfo.Category | Should -Be 'InvalidArgument'
            $err.ErrorDetails.RecommendedAction | Should -BeLike '*-ToolChoice auto*'
        }

        It 'never logs the key' {
            $output = Invoke-AzFoundryChat -Model 'claude-haiku-5-5' -Prompt 'hi' -Verbose -Debug 4>&1 5>&1
            ($output | Out-String) | Should -Not -Match ([regex]::Escape($testKey))
        }
    }
}
