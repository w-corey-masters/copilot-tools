#requires -Version 7.0
<#
.SYNOPSIS
    Exposes Markdown pages as MCP tools over stdio.

.DESCRIPTION
    ResourceToolMcpServer turns each Markdown file in a flat directory into a
    no-argument MCP tool. Each file must contain strict frontmatter with exactly
    a title and description. Tool calls return the Markdown body without the
    frontmatter.

.PARAMETER PagesPath
    Path to the flat directory containing the Markdown pages.

.EXAMPLE
    pwsh -NoProfile -File .\Start-ResourceToolMcpServer.ps1 -PagesPath .\pages
#>
[CmdletBinding()]
param(
    [string] $PagesPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DefaultProtocolVersion = '2025-11-25'
$script:ServerName = 'ResourceToolMcpServer'
$script:ServerVersion = '1.0.0'
$script:ToolNameRegex = '^[a-z0-9_.-]{1,128}$'

function Write-ResourceToolLog
{
    param([Parameter(Mandatory)][string] $Message)

    [Console]::Error.WriteLine("[ResourceToolMcpServer] $Message")
}

function ConvertFrom-ResourceToolScalar
{
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value,
        [Parameter(Mandatory)][string] $FieldName,
        [Parameter(Mandatory)][string] $FilePath
    )

    $trimmed = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        throw "Frontmatter field '$FieldName' must not be empty in '$FilePath'."
    }

    if ($trimmed.StartsWith('|') -or $trimmed.StartsWith('>'))
    {
        throw "Frontmatter field '$FieldName' must be a single-line scalar in '$FilePath'."
    }

    if ($trimmed.StartsWith("'") -or $trimmed.EndsWith("'"))
    {
        if ($trimmed.Length -lt 2 -or -not ($trimmed.StartsWith("'") -and $trimmed.EndsWith("'")))
        {
            throw "Frontmatter field '$FieldName' has mismatched quotes in '$FilePath'."
        }

        $innerValue = $trimmed.Substring(1, $trimmed.Length - 2)
        if ($innerValue.Replace("''", '').Contains("'"))
        {
            throw "Frontmatter field '$FieldName' has an invalid single-quoted value in '$FilePath'."
        }

        $trimmed = $innerValue.Replace("''", "'")
    }
    elseif ($trimmed.StartsWith('"') -or $trimmed.EndsWith('"'))
    {
        if ($trimmed.Length -lt 2 -or -not ($trimmed.StartsWith('"') -and $trimmed.EndsWith('"')))
        {
            throw "Frontmatter field '$FieldName' has mismatched quotes in '$FilePath'."
        }

        try
        {
            $trimmed = [string] ($trimmed | ConvertFrom-Json)
        }
        catch
        {
            throw "Frontmatter field '$FieldName' has an invalid quoted value in '$FilePath': $($_.Exception.Message)"
        }
    }
    elseif ($trimmed.StartsWith('[') -or
        $trimmed.StartsWith('{') -or
        $trimmed -match '^[&*!]' -or
        $trimmed -match '(^|\s)#')
    {
        throw "Frontmatter field '$FieldName' must be a plain or quoted single-line scalar in '$FilePath'."
    }

    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        throw "Frontmatter field '$FieldName' must not be empty in '$FilePath'."
    }

    return $trimmed
}

function ConvertTo-ResourceToolName
{
    param([Parameter(Mandatory)][string] $Title)

    $name = $Title.ToLowerInvariant()
    $name = [regex]::Replace($name, '[^a-z0-9_.-]+', '-')
    $name = $name.Trim('.', '-', '_')

    if ([string]::IsNullOrWhiteSpace($name))
    {
        throw "Title '$Title' does not produce a valid MCP tool name."
    }

    if ($name.Length -gt 128 -or $name -notmatch $script:ToolNameRegex)
    {
        throw "Title '$Title' produces invalid MCP tool name '$name'. Names must match $($script:ToolNameRegex)."
    }

    return $name
}

function Read-ResourceToolPage
{
    param([Parameter(Mandatory)][string] $Path)

    $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false, $true))
    $match = [regex]::Match(
        $text,
        '\A---\r?\n(?<frontmatter>.*?)\r?\n---(?:\r?\n|\z)(?<body>.*)\z',
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    if (-not $match.Success)
    {
        throw "Markdown file '$Path' must begin with frontmatter delimited by '---'."
    }

    $fields = @{}
    $frontmatterLines = $match.Groups['frontmatter'].Value -split '\r?\n'
    foreach ($line in $frontmatterLines)
    {
        if ([string]::IsNullOrWhiteSpace($line))
        {
            throw "Frontmatter in '$Path' must contain only the title and description field lines."
        }

        $fieldMatch = [regex]::Match($line, '^(?<name>[A-Za-z][A-Za-z0-9_-]*)\s*:\s*(?<value>.*)$')
        if (-not $fieldMatch.Success)
        {
            throw "Invalid frontmatter line in '$Path': '$line'."
        }

        $fieldName = $fieldMatch.Groups['name'].Value.ToLowerInvariant()
        if ($fieldName -notin @('title', 'description'))
        {
            throw "Unsupported frontmatter field '$fieldName' in '$Path'. Only title and description are allowed."
        }

        if ($fields.ContainsKey($fieldName))
        {
            throw "Duplicate frontmatter field '$fieldName' in '$Path'."
        }

        $fields[$fieldName] = ConvertFrom-ResourceToolScalar `
            -Value $fieldMatch.Groups['value'].Value `
            -FieldName $fieldName `
            -FilePath $Path
    }

    foreach ($requiredField in @('title', 'description'))
    {
        if (-not $fields.ContainsKey($requiredField))
        {
            throw "Missing frontmatter field '$requiredField' in '$Path'."
        }
    }

    return @{
        Title       = $fields.title
        Description = $fields.description
        Body        = $match.Groups['body'].Value
        Path        = $Path
    }
}

function Import-ResourceToolPages
{
    param([Parameter(Mandatory)][string] $Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container))
    {
        throw "Pages directory not found: '$Path'."
    }

    $resolvedPath = (Resolve-Path -LiteralPath $Path).Path
    $directoryItem = Get-Item -LiteralPath $resolvedPath -Force
    if ($directoryItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
    {
        throw "Pages directory must not be a reparse point: '$resolvedPath'."
    }

    $entries = @(Get-ChildItem -LiteralPath $resolvedPath -Force | Sort-Object Name)
    if ($entries.Count -eq 0)
    {
        throw "Pages directory is empty: '$resolvedPath'."
    }

    $tools = [ordered] @{}
    $seenTitles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $seenNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($entry in $entries)
    {
        if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        {
            throw "Pages directory contains a reparse point: '$($entry.FullName)'."
        }

        if (-not $entry.PSIsContainer -and -not $entry.Extension.Equals('.md', [System.StringComparison]::OrdinalIgnoreCase))
        {
            throw "Pages directory contains a non-Markdown file: '$($entry.FullName)'."
        }

        if ($entry.PSIsContainer)
        {
            throw "Pages directory must be flat and cannot contain subdirectories: '$($entry.FullName)'."
        }

        $page = Read-ResourceToolPage -Path $entry.FullName
        if (-not $seenTitles.Add($page.Title))
        {
            throw "Duplicate page title '$($page.Title)' in '$($entry.FullName)'."
        }

        $toolName = ConvertTo-ResourceToolName -Title $page.Title
        if (-not $seenNames.Add($toolName))
        {
            throw "Page title '$($page.Title)' produces duplicate MCP tool name '$toolName' in '$($entry.FullName)'."
        }

        $tools[$toolName] = @{
            name        = $toolName
            title       = $page.Title
            description = $page.Description
            body        = $page.Body
            path        = $page.Path
        }
    }

    return @{
        ServerInfo = @{
            name    = $script:ServerName
            version = $script:ServerVersion
        }
        Tools      = $tools
        PagesPath  = $resolvedPath
    }
}

function Write-ResourceToolMessage
{
    param([Parameter(Mandatory)][System.Collections.IDictionary] $Message)

    $json = $Message | ConvertTo-Json -Compress -Depth 25
    [Console]::Out.WriteLine($json)
    [Console]::Out.Flush()
}

function Write-ResourceToolResult
{
    param($Id, $Result)

    Write-ResourceToolMessage -Message @{ jsonrpc = '2.0'; id = $Id; result = $Result }
}

function Write-ResourceToolJsonRpcError
{
    param($Id, [Parameter(Mandatory)][int] $Code, [Parameter(Mandatory)][string] $Message)

    Write-ResourceToolMessage -Message @{
        jsonrpc = '2.0'
        id      = $Id
        error   = @{ code = $Code; message = $Message }
    }
}

function Invoke-ResourceToolInitialize
{
    param($Id, $Params, [Parameter(Mandatory)] $State)

    $hasValidParams = $Params -is [System.Collections.IDictionary] -and
        $Params.Contains('protocolVersion') -and
        $Params.protocolVersion -is [string] -and
        -not [string]::IsNullOrWhiteSpace($Params.protocolVersion) -and
        $Params.Contains('capabilities') -and
        $Params.capabilities -is [System.Collections.IDictionary] -and
        $Params.Contains('clientInfo') -and
        $Params.clientInfo -is [System.Collections.IDictionary] -and
        $Params.clientInfo.Contains('name') -and
        $Params.clientInfo.name -is [string] -and
        -not [string]::IsNullOrWhiteSpace($Params.clientInfo.name) -and
        $Params.clientInfo.Contains('version') -and
        $Params.clientInfo.version -is [string] -and
        -not [string]::IsNullOrWhiteSpace($Params.clientInfo.version)

    if (-not $hasValidParams)
    {
        Write-ResourceToolJsonRpcError -Id $Id -Code -32602 -Message 'Invalid params: initialize requires protocolVersion, capabilities, and clientInfo.'
        return
    }

    $protocolVersion = $script:DefaultProtocolVersion
    if ($Params.protocolVersion -eq $script:DefaultProtocolVersion)
    {
        $protocolVersion = [string] $Params.protocolVersion
    }

    Write-ResourceToolResult -Id $Id -Result @{
        protocolVersion = $protocolVersion
        capabilities    = @{ tools = @{ listChanged = $false } }
        serverInfo      = $State.ServerInfo
        instructions    = 'Use these tools to load the relevant Markdown context on demand.'
    }
}

function Invoke-ResourceToolList
{
    param($Id, [Parameter(Mandatory)] $State)

    $toolList = foreach ($name in $State.Tools.Keys)
    {
        $tool = $State.Tools[$name]
        @{
            name        = $tool.name
            title       = $tool.title
            description = $tool.description
            inputSchema = @{
                type                 = 'object'
                properties           = @{}
                additionalProperties = $false
            }
        }
    }

    Write-ResourceToolResult -Id $Id -Result @{ tools = @($toolList) }
}

function Invoke-ResourceToolCall
{
    param($Id, $Params, [Parameter(Mandatory)] $State)

    if ($Params -isnot [System.Collections.IDictionary] -or
        -not $Params.Contains('name') -or
        [string]::IsNullOrWhiteSpace([string] $Params.name))
    {
        Write-ResourceToolJsonRpcError -Id $Id -Code -32602 -Message "Invalid params: 'name' is required."
        return
    }

    $name = [string] $Params.name
    if ($Params.Contains('arguments'))
    {
        if ($Params.arguments -isnot [System.Collections.IDictionary])
        {
            Write-ResourceToolJsonRpcError -Id $Id -Code -32602 -Message "Invalid params: 'arguments' must be an object."
            return
        }

        if ($Params.arguments.Count -ne 0)
        {
            Write-ResourceToolJsonRpcError -Id $Id -Code -32602 -Message "Invalid params: this tool accepts no arguments."
            return
        }
    }

    if (-not $State.Tools.Contains($name))
    {
        Write-ResourceToolJsonRpcError -Id $Id -Code -32602 -Message "Unknown tool: '$name'."
        return
    }

    Write-ResourceToolResult -Id $Id -Result @{
        content = @(@{ type = 'text'; text = $State.Tools[$name].body })
        isError = $false
    }
}

function Start-ResourceToolMcpServer
{
    param([Parameter(Mandatory)][string] $Path)

    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    [Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)

    try
    {
        $state = Import-ResourceToolPages -Path $Path
    }
    catch
    {
        Write-ResourceToolLog -Message "Fatal: $($_.Exception.Message)"
        return 1
    }

    Write-ResourceToolLog -Message "Loaded $($state.Tools.Count) tool(s) from '$($state.PagesPath)'. Ready on stdio."

    while ($true)
    {
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { break }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        try
        {
            $request = $line | ConvertFrom-Json -AsHashtable
        }
        catch
        {
            Write-ResourceToolJsonRpcError -Id $null -Code -32700 -Message 'Parse error: invalid JSON.'
            continue
        }

        if ($request -isnot [System.Collections.IDictionary])
        {
            Write-ResourceToolJsonRpcError -Id $null -Code -32600 -Message 'Invalid request: request must be a JSON object.'
            continue
        }

        $hasId = $request.Contains('id')
        $id = if ($hasId) { $request.id } else { $null }
        $hasValidId = -not $hasId -or
            $id -is [string] -or
            $id -is [sbyte] -or
            $id -is [byte] -or
            $id -is [int16] -or
            $id -is [uint16] -or
            $id -is [int32] -or
            $id -is [uint32] -or
            $id -is [int64] -or
            $id -is [uint64] -or
            $id -is [single] -or
            $id -is [double] -or
            $id -is [decimal]

        if (-not $request.Contains('jsonrpc') -or $request.jsonrpc -ne '2.0' -or -not $hasValidId)
        {
            Write-ResourceToolJsonRpcError -Id $null -Code -32600 -Message 'Invalid request: expected a JSON-RPC 2.0 object with a valid id.'
            continue
        }

        if (-not $request.Contains('method') -or $request.method -isnot [string])
        {
            Write-ResourceToolJsonRpcError -Id $(if ($hasId) { $id } else { $null }) -Code -32600 -Message "Invalid request: 'method' must be a string."
            continue
        }

        $method = [string] $request.method
        $params = if ($request.Contains('params')) { $request.params } else { $null }

        if ([string]::IsNullOrWhiteSpace($method))
        {
            if ($hasId)
            {
                Write-ResourceToolJsonRpcError -Id $id -Code -32600 -Message "Invalid request: missing 'method'."
            }
            continue
        }

        try
        {
            switch ($method)
            {
                'initialize' { if ($hasId) { Invoke-ResourceToolInitialize -Id $id -Params $params -State $state } }
                'tools/list' { if ($hasId) { Invoke-ResourceToolList -Id $id -State $state } }
                'tools/call' { if ($hasId) { Invoke-ResourceToolCall -Id $id -Params $params -State $state } }
                'ping'       { if ($hasId) { Write-ResourceToolResult -Id $id -Result @{} } }
                default
                {
                    if ($method -like 'notifications/*' -or -not $hasId)
                    {
                        continue
                    }

                    Write-ResourceToolJsonRpcError -Id $id -Code -32601 -Message "Method not found: $method"
                }
            }
        }
        catch
        {
            Write-ResourceToolLog -Message "Handler error for '$method': $($_.Exception.Message)"
            if ($hasId)
            {
                Write-ResourceToolJsonRpcError -Id $id -Code -32603 -Message "Internal error: $($_.Exception.Message)"
            }
        }
    }

    Write-ResourceToolLog -Message 'Shutting down.'
    return 0
}

if ($MyInvocation.InvocationName -ne '.')
{
    if ([string]::IsNullOrWhiteSpace($PagesPath))
    {
        Write-ResourceToolLog -Message "Fatal: -PagesPath is required."
        exit 1
    }

    exit (Start-ResourceToolMcpServer -Path $PagesPath)
}
