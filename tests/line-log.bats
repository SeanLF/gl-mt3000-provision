#!/usr/bin/env bats

setup() {
    TMP="$(mktemp -d)"
    export LINE_LOG_DIR="$TMP/line-log"
    export LINE_LOG_TMP="$TMP/tmp"
    export LINE_LOG_CARRIER="$TMP/carrier"
    export FAKE_DIR="$TMP/fake"
    mkdir -p "$LINE_LOG_DIR" "$LINE_LOG_TMP" "$FAKE_DIR"
    printf '1\n' > "$LINE_LOG_CARRIER"
    export LINE_LOG_LOSS_COUNT=4
    export LINE_LOG_PROBE_ACTION=fake-action
    export FAKE_GW=198.51.100.1
    export FAKE_WAN_UP=true
    export PATH="$BATS_TEST_DIRNAME/shims/line-log:$PATH"
    export LUA_PATH="$BATS_TEST_DIRNAME/shims/line-log/lua/?.lua;${LUA_PATH:-};$BATS_TEST_DIRNAME/shims/line-log/lua-fallback/?.lua;;"
    if command -v lua5.4 >/dev/null 2>&1; then
        LUA_BIN=lua5.4
    else
        LUA_BIN=lua
    fi
    EVENTS="$LINE_LOG_DIR/events.log"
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
    grep -q " wan ifup$" "$EVENTS"
    grep -q " wan ifdown$" "$EVENTS"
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
    grep -Eq " loss 198\.51\.100\.1 \(isp-gw\) 0/4, 1\.1\.1\.1 2/4, 8\.8\.8\.8 0/4 lost$" "$EVENTS"
}

@test "probe: trace runs for each far host when far hosts lose at least half and gateways lose at most a quarter" {
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    printf '1' > "$FAKE_DIR/loss-8.8.8.8"
    run_ll probe
    [ "$status" -eq 0 ]
    [ "$(grep -c " trace " "$EVENTS" || true)" -eq 2 ]
    grep -q " trace 1.1.1.1: 1 192.168.0.1, 2 198.51.100.254, 3 \*$" "$EVENTS"
    grep -q " trace 8.8.8.8: 1 192.168.0.1, 2 198.51.100.254, 3 \*$" "$EVENTS"
}

@test "probe: no trace when a far host answers enough" {
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q " loss " "$EVENTS"
    ! grep -q " trace " "$EVENTS"
}

@test "probe: no trace when the gateway loses more than a quarter" {
    printf '2' > "$FAKE_DIR/loss-198.51.100.1"
    printf '0' > "$FAKE_DIR/loss-1.1.1.1"
    printf '0' > "$FAKE_DIR/loss-8.8.8.8"
    run_ll probe
    [ "$status" -eq 0 ]
    grep -q " loss " "$EVENTS"
    ! grep -q " trace " "$EVENTS"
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
    grep -Eq " internet-down since [^;]+; link up, lease up; gateway 198\.51\.100\.1 silent; modem 192\.168\.100\.1 silent; route: default via 198\.51\.100\.1 dev eth0" "$EVENTS"
    grep -q " internet-action fake-action$" "$EVENTS"
    grep -Eq " internet back [0-9]+s after 'fake-action' \(down since [^)]+\)$" "$EVENTS"
    grep -q "fake-action" "$FAKE_DIR/actions"
    [ ! -e "$LINE_LOG_TMP/line-log.probe" ]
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
    grep -q " modem-log \[2026-01-02 03:04:05 UTC\] 1 lvl5 synthetic modem entry one$" "$EVENTS"
    grep -q " modem-log \[2026-01-02 03:05:06 UTC\] 2 lvl6 synthetic modem entry two$" "$EVENTS"
    [ "$(grep -c " modem-log " "$EVENTS" || true)" -eq 2 ]
    run_ll modem
    [ "$status" -eq 0 ]
    [ "$(grep -c " modem-log " "$EVENTS" || true)" -eq 2 ]
}

@test "modem: a timeout logs unreachable and does not create login-failed" {
    write_modem_login
    printf 'timeout' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q " modem-unreachable no response$" "$EVENTS"
    [ ! -e "$LINE_LOG_DIR/login-failed" ]
    [ -e "$LINE_LOG_TMP/line-log.modem-down" ]
}

@test "modem: a rejected login creates login-failed" {
    write_modem_login
    printf 'rejected' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q " modem-login-failed " "$EVENTS"
    [ -e "$LINE_LOG_DIR/login-failed" ]
}

@test "modem: salt none with a non-blank password is refused" {
    write_modem_login
    printf 'salt-none' > "$FAKE_DIR/modem-mode"
    run_ll modem
    [ "$status" -eq 0 ]
    grep -q " modem-api-error modem offers plaintext login for a non-blank password; refusing to send it$" "$EVENTS"
    [ ! -e "$LINE_LOG_DIR/login-failed" ]
    [ "$(grep -c "session/login" "$FAKE_DIR/curl.log" || true)" -eq 1 ]
}

@test "heartbeat: sends only lines past the offset and advances the offset only on success" {
    printf 'https://example.invalid/ping\n' > "$LINE_LOG_DIR/hc.url"
    printf 'first line\n' > "$EVENTS"
    printf '%s' "$(wc -c < "$EVENTS" | tr -d ' ')" > "$LINE_LOG_DIR/hc.offset"
    printf 'second line\nthird line\n' >> "$EVENTS"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    printf 'second line\nthird line\n' > "$TMP/expected-body"
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$(wc -c < "$EVENTS" | tr -d ' ')" ]
    run_ll heartbeat
    [ "$status" -eq 0 ]
    [ ! -s "$FAKE_DIR/hc-body" ]
    printf 'fourth line\n' >> "$EVENTS"
    offset_before="$(cat "$LINE_LOG_DIR/hc.offset")"
    touch "$FAKE_DIR/hc-fail"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    printf 'fourth line\n' > "$TMP/expected-body"
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$offset_before" ]
    rm "$FAKE_DIR/hc-fail"
    run_ll heartbeat
    [ "$status" -eq 0 ]
    cmp "$TMP/expected-body" "$FAKE_DIR/hc-body"
    [ "$(cat "$LINE_LOG_DIR/hc.offset")" = "$(wc -c < "$EVENTS" | tr -d ' ')" ]
}
