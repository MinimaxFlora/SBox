#!/usr/bin/env bats
load helper

setup() { setup_sandbox; }

@test "cert domain applies ACME to direct tls nodes and reuses it" {
    run run_sb cert domain example.com
    [ "$status" -eq 0 ]
    grep -q '^mode=domain' "$SB233_ETC/cert.conf"
    run run_sb add hy2 8443 pw
    [ "$status" -eq 0 ]
    [[ "$output" == *"hysteria2://pw@example.com:8443?sni=example.com"* ]]
    [[ "$output" != *"insecure"* ]]
    [ "$(jq -r '.inbounds[0].tls.certificate_provider.type' "$SB233_ETC/conf/Hysteria2-8443.json")" = "acme" ]
    # Later nodes reuse the stored domain without asking again.
    run run_sb add tuic 10001
    [ "$status" -eq 0 ]
    [[ "$output" == *"@example.com:10001"* ]]
    run run_sb add trojan 10002 pw2
    [[ "$output" == *"trojan://pw2@example.com:10002"* ]]
    run run_sb add anytls 10003 pw3
    [[ "$output" == *"anytls://pw3@example.com:10003"* ]]
    run run_sb add quic 10004
    [ "$status" -eq 0 ]
    [ "$(jq -r '.inbounds[0].tls.certificate_provider.domain[0]' "$SB233_ETC/conf/VMess-QUIC-10004.json")" = "example.com" ]
}

@test "cert self switches existing nodes back to self-signed" {
    run_sb cert domain example.com >/dev/null
    run_sb add hy2 8443 pw >/dev/null
    run run_sb cert self
    [ "$status" -eq 0 ]
    grep -q '^mode=self' "$SB233_ETC/cert.conf"
    [ "$(jq -r '.inbounds[0].tls.certificate_path' "$SB233_ETC/conf/Hysteria2-8443.json")" = "$SB233_ETC/bin/tls.cer" ]
    run run_sb url hy2
    [[ "$output" == *"insecure=1"* ]]
}

@test "cert domain validates dns resolution" {
    export SB233_SKIP_DNS_CHECK=0
    # Mock DoH answers with the sandbox public IP, so this passes.
    run run_sb cert domain example.com
    [ "$status" -eq 0 ]
    export SB233_PUBLIC_IP="198.51.100.99"
    run run_sb cert domain other.example.com
    [ "$status" -ne 0 ]
}

@test "anytls explicit domain uses ACME and is remembered" {
    run run_sb add anytls 10003 pw example.net
    [ "$status" -eq 0 ]
    [[ "$output" == *"anytls://pw@example.net:10003"* ]]
    grep -q '^domain=example.net' "$SB233_ETC/cert.conf"
}

@test "cert status reports current mode" {
    run run_sb cert status
    [ "$status" -eq 0 ]
    run_sb cert domain example.com >/dev/null
    run run_sb cert status
    [[ "$output" == *"example.com"* ]]
}

@test "old core uses legacy acme field" {
    make_mock_core "$SB233_ETC/bin/sing-box" "1.13.0"
    run_sb cert domain example.com >/dev/null
    run run_sb add hy2 8443 pw
    [ "$status" -eq 0 ]
    [ "$(jq -r '.inbounds[0].tls.acme.domain[0]' "$SB233_ETC/conf/Hysteria2-8443.json")" = "example.com" ]
}
