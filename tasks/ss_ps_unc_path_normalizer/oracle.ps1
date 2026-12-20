Set-StrictMode -Version Latest

function ConvertTo-NormalizedUncPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'Path cannot be empty.' }
    $norm = $Path.Trim() -replace '/', '\'
    if (-not $norm.StartsWith('\\') -or $norm.StartsWith('\\\')) {
        throw "Invalid UNC path: '$Path'"
    }

    $rest = $norm.Substring(2)
    $parts = @($rest -split '\\' | Where-Object { $_ -ne '' })
    if ($parts.Count -lt 2) {
        throw "UNC path must include both server and share: '$Path'"
    }

    $server = $parts[0].ToLowerInvariant()
    $share = $parts[1].ToLowerInvariant()
    if ($server -in @('.', '..') -or $share -in @('.', '..')) {
        throw "Invalid server or share segment in UNC path: '$Path'"
    }

    $stack = [System.Collections.Generic.List[string]]::new()
    for ($i = 2; $i -lt $parts.Count; $i++) {
        $seg = $parts[$i]
        if ($seg -eq '.') { continue }
        if ($seg -eq '..') {
            if ($stack.Count -eq 0) {
                throw "UNC path traversal above share root is forbidden: '$Path'"
            }
            $stack.RemoveAt($stack.Count - 1)
        } else {
            $stack.Add($seg)
        }
    }

    if ($stack.Count -eq 0) {
        return "\\$server\$share"
    }
    return "\\$server\$share\" + ($stack -join '\')
}
