#!/usr/bin/env bats

setup() {
    TMP="$(mktemp -d)"
    export LINE_LOG_DIR="$TMP/line-log"
    export LINE_LOG_TMP="$TMP/tmp"
    export LINE_LOG_CARRIER="$TMP/carrier"
    export FAKE_DIR="$TMP/fake"
    mkdir -p "$LINE_LOG_DIR" "$LINE_LOG_TMP" "$FAKE_DIR"
    printf '1\n' > "$LINE_LOG_CARRIER"
    printf '02:00:00:00:00:01\n' > "$LINE_LOG_DIR/modem.mac"
    export LINE_LOG_LOSS_COUNT=4
    export LINE_LOG_PROBE_ACTION=fake-action
    export FAKE_GW=198.51.100.1
    export FAKE_GW_MAC=02:00:00:00:00:01
    export FAKE_WAN_UP=true
    export PATH="$BATS_TEST_DIRNAME/shims/line-log:$PATH"
    export LUA_PATH="$BATS_TEST_DIRNAME/shims/line-log/lua/?.lua;${LUA_PATH:-};$BATS_TEST_DIRNAME/shims/line-log/lua-fallback/?.lua;;"
    if command -v lua5.4 >/dev/null 2>&1; then
        LUA_BIN=lua5.4
    else
        LUA_BIN=lua
    fi
    EVENTS="$LINE_LOG_DIR/events.jsonl"
}

teardown() {
    rm -rf "$TMP"
}

run_ll() {
    run "$LUA_BIN" "${LINE_LOG_BIN:-./build/line-log}" "$@"
}

write_modem_login() {
    printf 'testpass\n' > "$LINE_LOG_DIR/modem.pass"
    printf 'testuser\n' > "$LINE_LOG_DIR/modem.user"
}

@test "wan: ifup and ifdown are logged" {
    run_ll wan ifup
    [ "$status" -eq 0 ]
    run_ll wan ifdown
    [ "$status" -eq 0 ]
    grep -q '"kind":"wan"' "$EVENTS"
    grep -q '"action":"ifup"' "$EVENTS"
    grep -q '"action":"ifdown"' "$EVENTS"
    [ ! -e "$LINE_LOG_DIR/events.log" ]
}

@test "selftest: passes" {
    run_ll selftest
    [ "$status" -eq 0 ]
    [[ "$output" == *"line-log selftest ok"* ]]
}

@test "probe: all far hosts answer and nothing is logged" {
    run_ll probe
    [ "$status" -eq 0 ]
    [ ! -s "$EVENTS" ]
    [ ! -e "$LINE_LOG_TMP/line-log.probe" ]
}

@test "probe: loss is logged with counts per host" {
    printf '2' > "$FAKE_DIR/loss-1.1.1.1"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q '"kind":"loss"' "$EVENTS"
    grep -q '"host":"198.51.100.1"' "$EVENTS"
    grep -q '"role":"isp-gw"' "$EVENTS"
    grep -q '"host":"1.1.1.1"' "$EVENTS"
    grep -q '"role":"far"' "$EVENTS"
    grep -q '"lost":2' "$EVENTS"
    grep -q '"sent":4' "$EVENTS"
}

@test "probe: trace runs for each far host when far hosts lose at least half and gateways lose at most a quarter" {
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    printf '1' > "$FAKE_DIR/loss-8.8.8.8"
    run_ll probe
    [ "$status" -eq 0 ]
    [ "$(grep -c '"kind":"trace"' "$EVENTS" || true)" -eq 2 ]
    grep -q '"host":"1.1.1.1"' "$EVENTS"
    grep -q '"host":"8.8.8.8"' "$EVENTS"
    grep -q '"ip":"198.51.100.254"' "$EVENTS"
    grep -q '"ip":null' "$EVENTS"
}

@test "probe: no trace when a far host answers enough" {
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q '"kind":"loss"' "$EVENTS"
    ! grep -q '"kind":"trace"' "$EVENTS"
}

@test "probe: no trace when the gateway loses more than a quarter" {
    printf '2' > "$FAKE_DIR/loss-198.51.100.1"
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    printf '0' > "$FAKE_DIR/loss-8.8.8.8"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q '"kind":"loss"' "$EVENTS"
    ! grep -q '"kind":"trace"' "$EVENTS"
}

@test "probe: three failed minutes log internet-down, run the action once and log the return" {
    touch "$FAKE_DIR/ping-down-all"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q "^1 " "$LINE_LOG_TMP/line-log.probe"
    ! grep -q "internet-down" "$EVENTS" 2>/dev/null
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q "^2 " "$LINE_LOG_TMP/line-log.probe"
    ! grep -q "internet-down" "$EVENTS" 2>/dev/null
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q '"kind":"internet-down"' "$EVENTS"
    grep -q '"gateway":"198.51.100.1"' "$EVENTS"
    grep -q '"gateway_answers":false' "$EVENTS"
    grep -q '"modem":"198.51.100.1"' "$EVENTS"
    grep -q '"modem_answers":false' "$EVENTS"
    grep -q '"route":"default via 198.51.100.1 dev eth0' "$EVENTS"
    grep -q '"kind":"internet-action"' "$EVENTS"
    grep -q '"action":"fake-action"' "$EVENTS"
    grep -q '"kind":"internet"' "$EVENTS"
    grep -q '"state":"back"' "$EVENTS"
    grep -q '"after_s":' "$EVENTS"
    grep -q "fake-action" "$FAKE_DIR/actions"
    [ ! -e "$LINE_LOG_TMP/line-log.probe" ]
}

@test "probe: modem is null when the gateway MAC does not match modem.mac" {
    export FAKE_GW_MAC=02:00:00:00:00:99
    touch "$FAKE_DIR/ping-down-all"
    run_ll probe
    run_ll probe
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q '"kind":"internet-down"' "$EVENTS"
    grep -q '"modem":null' "$EVENTS"
    grep -q '"modem_answers":null' "$EVENTS"
}

@test "probe: link down or lease down resets probe state without logging" {
    printf '2 2026-01-02T03:04:05+0000' > "$LINE_LOG_TMP/line-log.probe"
    printf '0\n' > "$LINE_LOG_CARRIER"
    run_ll probe
    [ "$status" -eq 0 ]
    [ ! -e "$LINE_LOG_TMP/line-log.probe" ]
    printf '1\n' > "$LINE_LOG_CARRIER"
    printf '2 2026-01-02T03:04:05+0000' > "$LINE_LOG_TMP/line-log.probe"
    export FAKE_WAN_UP=false
    run_ll probe
    [ "$status" -eq 0 ]
    [ ! -e "$LINE_LOG_TMP/line-log.probe" ]
    [ ! -s "$EVENTS" ]
}

@test "modem: a successful poll logs new modem entries once" {
    write_modem_login
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q '"kind":"modem-log"' "$EVENTS"
    grep -q '"modem_time":"2026-01-02 03:04:05 UTC"' "$EVENTS"
    grep -q '"id":"1"' "$EVENTS"
    grep -q '"level":"5"' "$EVENTS"
    grep -q '"text":"synthetic modem entry one"' "$EVENTS"
    grep -q '"text":"synthetic modem entry two"' "$EVENTS"
    [ "$(grep -c '"kind":"modem-log"' "$EVENTS" || true)" -eq 2 ]
    run_ll modem
    [ "$status" -eq 0 ]
    [ "$(grep -c '"kind":"modem-log"' "$EVENTS" || true)" -eq 2 ]
}

@test "modem: a timeout logs unreachable and does not create login-failed" {
    write_modem_login
    printf 'timeout' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q '"kind":"modem-unreachable"' "$EVENTS"
    grep -q '"msg":"no response"' "$EVENTS"
    [ ! -e "$LINE_LOG_DIR/login-failed" ]
    [ -e "$LINE_LOG_TMP/line-log.modem-down" ]
}

@test "modem: a rejected login creates login-failed" {
    write_modem_login
    printf 'rejected' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q '"kind":"modem-login-failed"' "$EVENTS"
    [ -e "$LINE_LOG_DIR/login-failed" ]
}

@test "modem: salt none with a non-blank password is refused" {
    write_modem_login
    printf 'salt-none' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -Fq '"msg":"modem offers plaintext login for a non-blank password; refusing to send it"' "$EVENTS"
    [ ! -e "$LINE_LOG_DIR/login-failed" ]
    [ "$(grep -c "session/login" "$FAKE_DIR/curl.log" || true)" -eq 1 ]
}

@test "modem: polling does nothing when the gateway MAC does not match" {
    write_modem_login
    export FAKE_GW_MAC=02:00:00:00:00:99
    run_ll modem
    [ "$status" -eq 0 ]
    [ ! -s "$EVENTS" ]
    [ ! -e "$FAKE_DIR/curl.log" ]
}

@test "modem: polling does nothing when modem.mac is missing" {
    write_modem_login
    rm "$LINE_LOG_DIR/modem.mac"
    run_ll modem
    [ "$status" -eq 0 ]
    [ ! -s "$EVENTS" ]
    [ ! -e "$FAKE_DIR/curl.log" ]
}

@test "modem: a missing neighbour lladdr logs unreachable without a login, then reachable on recovery" {
    write_modem_login
    touch "$FAKE_DIR/neigh-empty"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q '"kind":"modem-unreachable"' "$EVENTS"
    [ -e "$LINE_LOG_TMP/line-log.modem-down" ]
    [ ! -e "$FAKE_DIR/curl.log" ]
    run_ll modem
    [ "$status" -eq 0 ]
    [ "$(grep -c '"kind":"modem-unreachable"' "$EVENTS" || true)" -eq 1 ]
    rm "$FAKE_DIR/neigh-empty"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q '"kind":"modem-reachable"' "$EVENTS"
    [ ! -e "$LINE_LOG_TMP/line-log.modem-down" ]
}

@test "heartbeat: sends only events past the offset and advances the offset only on success" {
    printf 'https://example.invalid/ping\n' > "$LINE_LOG_DIR/hc.url"
    printf '%s\n' '{"t":"2026-01-02T03:00:00+0000","kind":"wan","action":"ifup"}' > "$EVENTS"
    printf '%s' "$(wc -c < "$EVENTS" | tr -d ' ')" > "$LINE_LOG_DIR/hc.offset"
    printf '%s\n' '{"t":"2026-01-02T03:01:00+0000","kind":"wan","action":"ifdown"}' >> "$EVENTS"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    printf '2026-01-02T03:01:00+0000 wan ifdown\n' > "$TMP/expected-body"
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$(wc -c < "$EVENTS" | tr -d ' ')" ]
    run_ll heartbeat
    [ "$status" -eq 0 ]
    [ ! -s "$FAKE_DIR/hc-body" ]
    printf '%s\n' '{"t":"2026-01-02T03:02:00+0000","kind":"wan","action":"ifup"}' >> "$EVENTS"
    offset_before="$(cat "$LINE_LOG_DIR/hc.offset")"
    touch "$FAKE_DIR/hc-fail"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    printf '2026-01-02T03:02:00+0000 wan ifup\n' > "$TMP/expected-body"
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$offset_before" ]
    rm "$FAKE_DIR/hc-fail"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$(wc -c < "$EVENTS" | tr -d ' ')" ]
}

@test "heartbeat: an offset past the end of events.jsonl resets to the start" {
    printf 'https://example.invalid/ping\n' > "$LINE_LOG_DIR/hc.url"
    printf '%s\n' '{"t":"2026-01-02T03:00:00+0000","kind":"wan","action":"ifup"}' > "$EVENTS"
    printf '999999' > "$LINE_LOG_DIR/hc.offset"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    printf '2026-01-02T03:00:00+0000 wan ifup\n' > "$TMP/expected-body"
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$(wc -c < "$EVENTS" | tr -d ' ')" ]
}
