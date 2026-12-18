// Optional offline triage. No automatic trust decisions or online lookups.
rule Executable_headers {
  strings:
    $mach = { CF FA ED FE }
    $elf = { 7F 45 4C 46 }
    $wasm = { 00 61 73 6D }
    $pe = { 4D 5A }
  condition: any of them at 0
}

rule Dynamic_decoder_chain {
  strings:
    $exec1 = /\beval\s*\(/ nocase
    $exec2 = /new\s+Function\s*\(/ nocase
    $decode1 = /\batob\s*\(/ nocase
    $decode2 = /String\.fromCharCode\s*\(/ nocase
    $decode3 = /decodeURIComponent\s*\(/ nocase
  condition: any of ($exec*) and any of ($decode*)
}

rule Browser_data_and_transmission {
  strings:
    $input1 = "document.cookie" nocase
    $input2 = "navigator.clipboard.read" nocase
    $input3 = /localStorage\.getItem\s*\(/ nocase
    $tx1 = "sendBeacon(" nocase
    $tx2 = /\bfetch\s*\(/ nocase
    $tx3 = "XMLHttpRequest" nocase
    $tx4 = "new WebSocket" nocase
  condition: any of ($input*) and any of ($tx*)
}

rule Executable_inline_document {
  strings:
    $js = /javascript\s*:/ nocase
    $inline = /data:(text\/(html|javascript)|application\/(javascript|wasm))/ nocase
    $event = /\son(load|error|submit|focus|click)\s*=/ nocase
  condition: any of them
}

rule Legacy_command_execution {
  strings:
    $a = "ActiveXObject" nocase
    $b = "WScript.Shell" nocase
    $c = "powershell.exe" nocase
    $d = "mshta.exe" nocase
  condition: any of them
}

rule Miner_markers {
  strings:
    $a = "CoinHive." nocase
    $b = "stratum+tcp:" nocase
    $c = "cryptonight" nocase
    $d = "webminerpool" nocase
  condition: any of them
}

rule Data_url_hidden_frame {
  strings:
    $a = /<iframe[^>]{0,300}src\s*=\s*['"]data:/ nocase
    $b = /<iframe[^>]{0,300}srcdoc\s*=/ nocase
  condition: any of them
}
