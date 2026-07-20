#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $script:ServerScript = Join-Path $PSScriptRoot '..\Start-ResourceToolMcpServer.ps1'
    . $script:ServerScript

    function Write-TestPage
    {
        param(
            [Parameter(Mandatory)][string] $Directory,
            [string] $FileName = 'page.md',
            [string] $Name = 'database-overview',
            [string] $Title = 'Database Overview',
            [string] $Description = 'Explains the database architecture.',
            [string] $Body = "# Database`n`nBody text."
        )

        $content = "---`nname: $Name`ntitle: $Title`ndescription: $Description`n---`n$Body"
        [System.IO.File]::WriteAllText(
            (Join-Path $Directory $FileName),
            $content,
            [System.Text.UTF8Encoding]::new($false)
        )
    }

    function Invoke-TestServer
    {
        param(
            [Parameter(Mandatory)][string] $PagesPath,
            [Parameter(Mandatory)][string[]] $Messages,
            [Parameter(Mandatory)][string] $WorkingDirectory
        )

        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = (Get-Command pwsh -ErrorAction Stop).Source
        $startInfo.ArgumentList.Add('-NoProfile')
        $startInfo.ArgumentList.Add('-File')
        $startInfo.ArgumentList.Add($script:ServerScript)
        $startInfo.ArgumentList.Add('-PagesPath')
        $startInfo.ArgumentList.Add($PagesPath)
        $startInfo.WorkingDirectory = $WorkingDirectory
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)

        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        try
        {
            $process.Start() | Out-Null
            foreach ($message in $Messages)
            {
                $process.StandardInput.WriteLine($message)
            }
            $process.StandardInput.Close()

            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(10000))
            {
                $process.Kill($true)
                throw 'ResourceToolMcpServer did not exit after stdin closed.'
            }

            return @{
                ExitCode = $process.ExitCode
                StdOut   = $stdoutTask.GetAwaiter().GetResult()
                StdErr   = $stderrTask.GetAwaiter().GetResult()
            }
        }
        finally
        {
            $process.Dispose()
        }
    }
}

Describe 'ResourceToolMcpServer page parsing' {
    It 'parses the three supported fields and returns only the Markdown body' {
        Write-TestPage -Directory $TestDrive

        $page = Read-ResourceToolPage -Path (Join-Path $TestDrive 'page.md')

        $page.Name | Should -Be 'database-overview'
        $page.Title | Should -Be 'Database Overview'
        $page.Description | Should -Be 'Explains the database architecture.'
        $page.Body | Should -Be "# Database`n`nBody text."
    }

    It 'supports single-quoted and JSON-style double-quoted scalar values' {
        $content = @'
---
name: database-overview
title: 'Database: Overview'
description: "Explains database\u0020architecture."
---
Body
'@
        [System.IO.File]::WriteAllText((Join-Path $TestDrive 'quoted.md'), $content.TrimEnd(), [System.Text.UTF8Encoding]::new($false))

        $page = Read-ResourceToolPage -Path (Join-Path $TestDrive 'quoted.md')

        $page.Title | Should -Be 'Database: Overview'
        $page.Description | Should -Be 'Explains database architecture.'
    }

    It 'accepts a statically defined MCP-safe tool name' {
        { Test-ResourceToolName -Name 'database-storage-faq' -FilePath 'page.md' } |
            Should -Not -Throw
    }

    It 'rejects a file without frontmatter delimiters' {
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value '# No frontmatter'

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*must begin with frontmatter*"
    }

    It 'rejects an unknown frontmatter field' {
        $content = "---`nname: page`ntitle: Page`ndescription: Description`nowner: Team`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*Unsupported frontmatter field 'owner'*"
    }

    It 'rejects duplicate frontmatter fields' {
        $content = "---`nname: page`ntitle: Page`ntitle: Other`ndescription: Description`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*Duplicate frontmatter field 'title'*"
    }

    It 'rejects missing required frontmatter fields' -TestCases @(
        @{
            Content = "---`ntitle: Page`ndescription: Description`n---`nBody"
            Field = 'name'
        }
        @{
            Content = "---`nname: page`ntitle: Page`n---`nBody"
            Field = 'description'
        }
    ) {
        param($Content, $Field)
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $Content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*Missing frontmatter field '$Field'*"
    }

    It 'rejects empty frontmatter values' {
        $content = "---`nname: page`ntitle:`ndescription: Description`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*field 'title' must not be empty*"
    }

    It 'rejects multiline YAML scalar syntax' {
        $content = "---`nname: page`ntitle: Page`ndescription: |`n  Description`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw "*must be a single-line scalar*"
    }

    It 'rejects YAML collection syntax and comments' -TestCases @(
        @{ Value = '[one, two]' }
        @{ Value = '{ key: value }' }
        @{ Value = 'Description # comment' }
    ) {
        param($Value)
        $content = "---`nname: page`ntitle: Page`ndescription: $Value`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw '*must be a plain or quoted single-line scalar*'
    }

    It 'rejects malformed single-quoted values' {
        $content = "---`nname: page`ntitle: Page`ndescription: 'it isn't valid'`n---`nBody"
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.md') -Value $content -NoNewline

        { Read-ResourceToolPage -Path (Join-Path $TestDrive 'bad.md') } |
            Should -Throw '*invalid single-quoted value*'
    }

    It 'rejects names that are not already valid MCP tool names' {
        { Test-ResourceToolName -Name 'Database FAQ' -FilePath 'page.md' } |
            Should -Throw "*invalid MCP tool name 'Database FAQ'*"
    }
}

Describe 'ResourceToolMcpServer directory validation' {
    BeforeEach {
        $casePath = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory -Path $casePath | Out-Null
    }

    It 'loads Markdown files from only the supplied flat directory' {
        Write-TestPage -Directory $casePath -FileName 'database.md'

        $state = Import-ResourceToolPages -Path $casePath

        $state.Tools.Count | Should -Be 1
        $state.Tools.Contains('database-overview') | Should -BeTrue
        $state.ServerInfo.name | Should -Be 'ResourceToolMcpServer'
    }

    It 'uses the explicit name independently of the filename and title' {
        Write-TestPage -Directory $casePath -FileName 'renamed-page.md' -Name 'stable-tool-name' -Title 'New Display Title'

        $state = Import-ResourceToolPages -Path $casePath

        $state.Tools.Contains('stable-tool-name') | Should -BeTrue
        $state.Tools['stable-tool-name'].title | Should -Be 'New Display Title'
    }

    It 'rejects an empty directory' {
        { Import-ResourceToolPages -Path $casePath } | Should -Throw '*Pages directory is empty*'
    }

    It 'rejects non-Markdown files' {
        Set-Content -LiteralPath (Join-Path $casePath 'notes.txt') -Value 'text'

        { Import-ResourceToolPages -Path $casePath } | Should -Throw '*contains a non-Markdown file*'
    }

    It 'rejects subdirectories' {
        New-Item -ItemType Directory -Path (Join-Path $casePath 'nested') | Out-Null

        { Import-ResourceToolPages -Path $casePath } | Should -Throw '*cannot contain subdirectories*'
    }

    It 'rejects duplicate titles case-insensitively' {
        Write-TestPage -Directory $casePath -FileName 'one.md' -Title 'Database'
        Write-TestPage -Directory $casePath -FileName 'two.md' -Title 'DATABASE'

        { Import-ResourceToolPages -Path $casePath } | Should -Throw "*Duplicate page title 'DATABASE'*"
    }

    It 'rejects duplicate explicit tool names' {
        Write-TestPage -Directory $casePath -FileName 'one.md' -Name 'database-faq' -Title 'Database FAQ'
        Write-TestPage -Directory $casePath -FileName 'two.md' -Name 'database-faq' -Title 'Other title'

        { Import-ResourceToolPages -Path $casePath } | Should -Throw "*Duplicate MCP tool name 'database-faq'*"
    }
}

Describe 'ResourceToolMcpServer stdio protocol' {
    BeforeEach {
        $casePath = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $pagesPath = Join-Path $casePath 'Pages With Spaces'
        $workingPath = Join-Path $casePath 'Unrelated Working Directory'
        New-Item -ItemType Directory -Path $pagesPath, $workingPath | Out-Null
        Write-TestPage -Directory $pagesPath
    }

    It 'launches with the Copilot MCP argument shape and serves discovery and page content' {
        $messages = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Pester","version":"1.0"}}}',
            '{"jsonrpc":"2.0","method":"notifications/initialized"}',
            '{"jsonrpc":"2.0","id":2,"method":"tools/list"}',
            '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"database-overview","arguments":{}}}'
        )

        $result = Invoke-TestServer -PagesPath $pagesPath -Messages $messages -WorkingDirectory $workingPath
        $responses = @($result.StdOut.Trim() -split '\r?\n' | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })

        $result.ExitCode | Should -Be 0
        $responses.Count | Should -Be 3
        $responses[0].result.serverInfo.name | Should -Be 'ResourceToolMcpServer'
        $responses[1].result.tools[0].name | Should -Be 'database-overview'
        $responses[1].result.tools[0].description | Should -Be 'Explains the database architecture.'
        $responses[2].result.content[0].text | Should -Be "# Database`n`nBody text."
        $responses[2].result.isError | Should -BeFalse
        $result.StdOut | Should -Not -Match 'Loaded'
        $result.StdErr | Should -Match 'Loaded 1 tool'
    }

    It 'reports tool execution, parse, and method errors as valid JSON-RPC' {
        $messages = @(
            '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"missing"}}',
            '{not-json',
            '{"jsonrpc":"2.0","id":3,"method":"missing/method"}',
            '{"jsonrpc":"2.0","id":4,"method":"ping"}'
        )

        $result = Invoke-TestServer -PagesPath $pagesPath -Messages $messages -WorkingDirectory $workingPath
        $responses = @($result.StdOut.Trim() -split '\r?\n' | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })

        $responses.Count | Should -Be 4
        $responses[0].error.code | Should -Be -32602
        $responses[1].error.code | Should -Be -32700
        $responses[2].error.code | Should -Be -32601
        $responses[3].result.Count | Should -Be 0
    }

    It 'rejects invalid JSON-RPC envelopes and tool arguments' {
        $messages = @(
            '{"id":1,"method":"ping"}',
            '{"jsonrpc":"2.0","id":null,"method":"ping"}',
            '{"jsonrpc":"2.0","id":2,"method":123}',
            '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"database-overview","arguments":{"unexpected":true}}}'
        )

        $result = Invoke-TestServer -PagesPath $pagesPath -Messages $messages -WorkingDirectory $workingPath
        $responses = @($result.StdOut.Trim() -split '\r?\n' | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })

        $responses.Count | Should -Be 4
        $responses[0].error.code | Should -Be -32600
        $responses[1].error.code | Should -Be -32600
        $responses[2].error.code | Should -Be -32600
        $responses[3].error.code | Should -Be -32602
    }

    It 'returns its supported protocol version when the client requests an unsupported version' {
        $messages = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2099-01-01","capabilities":{},"clientInfo":{"name":"Pester","version":"1.0"}}}'
        )

        $result = Invoke-TestServer -PagesPath $pagesPath -Messages $messages -WorkingDirectory $workingPath
        $response = $result.StdOut.Trim() | ConvertFrom-Json -AsHashtable

        $response.result.protocolVersion | Should -Be '2025-11-25'
    }

    It 'rejects malformed initialization parameters' {
        $messages = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}'
        )

        $result = Invoke-TestServer -PagesPath $pagesPath -Messages $messages -WorkingDirectory $workingPath
        $response = $result.StdOut.Trim() | ConvertFrom-Json -AsHashtable

        $response.error.code | Should -Be -32602
    }

    It 'exits nonzero before protocol processing when startup validation fails' {
        Remove-Item -LiteralPath (Join-Path $pagesPath 'page.md')
        Set-Content -LiteralPath (Join-Path $pagesPath 'invalid.txt') -Value 'invalid'

        $result = Invoke-TestServer `
            -PagesPath $pagesPath `
            -Messages @('{"jsonrpc":"2.0","id":1,"method":"ping"}') `
            -WorkingDirectory $workingPath

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -BeNullOrEmpty
        $result.StdErr | Should -Match 'Fatal:'
        $result.StdErr | Should -Match 'non-Markdown file'
    }
}
