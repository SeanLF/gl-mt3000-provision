package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local modem = require "ll.modem"

local function log(kind, msg)
    return { type = "log", kind = kind, msg = msg }
end

describe("modem.step", function()
    setup(function() fake.reset() end)

    local failed_path = "/fake-line-log/login-failed"
    local cases = {
        {
            name = "existing login-failed stops with no actions",
            state = { phase = "init", down = false },
            obs = { login_failed = true, login_failed_path = failed_path },
            expected_state = { phase = "done", down = false, login_failed = true },
            expected_actions = {},
        },
        {
            name = "salt timeout logs unreachable and creates the down flag",
            state = { phase = "init", down = false },
            obs = { salts = nil, err = "no response", pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "done", down = true },
            expected_actions = {
                log("modem-unreachable", "no response"),
                { type = "create_down" },
            },
        },
        {
            name = "salt timeout while already down logs nothing again",
            state = { phase = "init", down = true },
            obs = { salts = nil, err = "no response", pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "done", down = true },
            expected_actions = {},
        },
        {
            name = "a salt response without a salt field is unreachable with the default message",
            state = { phase = "init", down = false },
            obs = { salts = {}, pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "done", down = true },
            expected_actions = {
                log("modem-unreachable", "no salt"),
                { type = "create_down" },
            },
        },
        {
            name = "a salt after a down streak clears the flag and logs reachable before login",
            state = { phase = "init", down = true },
            obs = { salts = { salt = "salt1", saltwebui = "web1" }, pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            expected_actions = {
                { type = "clear_down" },
                log("modem-reachable", ""),
                { type = "request_login" },
            },
        },
        {
            name = "a salt while already up requests login with no flag actions",
            state = { phase = "init", down = false },
            obs = { salts = { salt = "salt1", saltwebui = "web1" }, pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            expected_actions = {
                { type = "request_login" },
            },
        },
        {
            name = "salt none with a non-blank password refuses after the reachable log",
            state = { phase = "init", down = true },
            obs = { salts = { salt = "none" }, pass = "pw", login_failed_path = failed_path },
            expected_state = { phase = "done", down = false },
            expected_actions = {
                { type = "clear_down" },
                log("modem-reachable", ""),
                log("modem-api-error", "modem offers plaintext login for a non-blank password; refusing to send it"),
            },
        },
        {
            name = "salt none with a blank password proceeds to a plaintext login",
            state = { phase = "init", down = false },
            obs = { salts = { salt = "none" }, pass = "", login_failed_path = failed_path },
            expected_state = { phase = "want_login", down = false, salt = "none", pass = "" },
            expected_actions = {
                { type = "request_login" },
            },
        },
        {
            name = "login timeout logs unreachable and creates the down flag",
            state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            obs = { login = nil, err = "no response", login_failed_path = failed_path },
            expected_state = { phase = "done", down = true },
            expected_actions = {
                log("modem-unreachable", "no response"),
                { type = "create_down" },
            },
        },
        {
            name = "a rejected login logs and creates login-failed",
            state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            obs = { login = { message = "MSG_LOGIN_X" }, login_failed_path = failed_path },
            expected_state = { phase = "done", down = false, login_failed = true },
            expected_actions = {
                log("modem-login-failed", "stopping until mise run apply resets /fake-line-log/login-failed"),
                { type = "create_login_failed" },
            },
        },
        {
            name = "a login answer without the success message is a rejection",
            state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            obs = { login = {}, login_failed_path = failed_path },
            expected_state = { phase = "done", down = false, login_failed = true },
            expected_actions = {
                log("modem-login-failed", "stopping until mise run apply resets /fake-line-log/login-failed"),
                { type = "create_login_failed" },
            },
        },
        {
            name = "a successful login moves to logged in with no actions",
            state = { phase = "want_login", down = false, salt = "salt1", saltwebui = "web1", pass = "pw" },
            obs = { login = { message = "MSG_LOGIN_0" }, login_failed_path = failed_path },
            expected_state = { phase = "logged_in", down = false },
            expected_actions = {},
        },
    }
    for _, c in ipairs(cases) do
        it(c.name, function()
            local state, actions = modem.step(c.state, c.obs)
            assert.are.same(c.expected_state, state)
            assert.are.same(c.expected_actions, actions)
        end)
    end
end)

describe("modem.final_password", function()
    setup(function() fake.reset() end)

    it("returns the password as typed for salt none without hashing", function()
        local final = modem.final_password("pw", "none", nil, function() error("hash must not run", 0) end)
        assert.are.equal("pw", final)
    end)

    it("hashes twice with the salt and the web salt for a salted login", function()
        local function hash(pass, salt, iter, len)
            return pass .. "|" .. salt .. "|" .. iter .. "|" .. len
        end
        local final = modem.final_password("pw", "salt1", "web1", hash)
        assert.are.equal("pw|salt1|1000|16|web1|1000|16", final)
    end)
end)

describe("modem.cookie_token", function()
    setup(function() fake.reset() end)

    it("finds the auth cookie and keeps the first match", function()
        local jar = "example\tTRUE\t/\tFALSE\t0\tauth\ttoken1\nexample\tTRUE\t/\tFALSE\t0\tauth\ttoken2\n"
        assert.are.equal("token1", modem.cookie_token(jar))
        assert.is_nil(modem.cookie_token("example\tTRUE\t/\tFALSE\t0\tother\ttoken1\n"))
        assert.is_nil(modem.cookie_token(""))
        assert.is_nil(modem.cookie_token(nil))
    end)
end)

describe("modem.plan_entries", function()
    setup(function() fake.reset() end)

    it("plans firmware, boot and new log entries in order", function()
        local planned = modem.plan_entries({
            events = {},
            firmware = "fw2",
            boot = 1700000000,
            uptime = 60,
            data = { LogTbl = {
                { time = "2026-01-02 03:04:05 ", id = "1", level = "5", text = "synthetic one" },
                { time = "2026-01-02 03:05:06", id = "2", level = "6", text = "synthetic\ntwo" },
            } },
        })
        assert.are.same({
            { kind = "modem-firmware", firmware = "fw2" },
            { kind = "modem-boot", boot_epoch = 1700000000, uptime_s = 60 },
            { kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC", id = "1", level = "5", text = "synthetic one" },
            { kind = "modem-log", modem_time = "2026-01-02 03:05:06 UTC", id = "2", level = "6", text = "synthetic\ntwo" },
        }, planned)
    end)

    it("skips entries, firmware and boot already in the events log", function()
        local planned = modem.plan_entries({
            events = {
                { kind = "modem-firmware", firmware = "fw1" },
                { kind = "modem-boot", boot_epoch = 1699999950, uptime_s = 10 },
                { kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC", id = "1", level = "5", text = "synthetic one" },
            },
            firmware = "fw2",
            boot = 1700000000,
            uptime = 60,
            data = { LogTbl = {
                { time = "2026-01-02 03:04:05", id = "1", level = "5", text = "synthetic one" },
                { time = "2026-01-02 03:06:07", id = "3", level = "5", text = "synthetic three" },
                { time = "2026-01-02 03:06:07", id = "3", level = "5", text = "synthetic three" },
            } },
        })
        assert.are.same({
            { kind = "modem-firmware", firmware = "fw2", was = "fw1" },
            { kind = "modem-log", modem_time = "2026-01-02 03:06:07 UTC", id = "3", level = "5", text = "synthetic three" },
        }, planned)
    end)

    it("skips entries already in the legacy events text", function()
        local planned = modem.plan_entries({
            events = {},
            events_text = table.concat({
                "2026-01-02T03:00:00+0000 modem-firmware fw1",
                "2026-01-02T03:00:00+0000 modem-boot 1699999950 (x) uptime=10",
                "2026-01-02T03:00:00+0000 modem-log [2026-01-02 03:04:05 UTC] 1 lvl5 synthetic one",
                "",
            }, "\n"),
            firmware = "fw2",
            boot = 1700000000,
            uptime = 60,
            data = { LogTbl = {
                { time = "2026-01-02 03:04:05", id = "1", level = "5", text = "synthetic one" },
                { time = "2026-01-02 03:06:07", id = "3", level = "5", text = "synthetic three" },
            } },
        })
        assert.are.same({
            { kind = "modem-firmware", firmware = "fw2", was = "fw1" },
            { kind = "modem-log", modem_time = "2026-01-02 03:06:07 UTC", id = "3", level = "5", text = "synthetic three" },
        }, planned)
    end)

    it("plans nothing for NA firmware, an unchanged boot and no new entries", function()
        local planned = modem.plan_entries({
            events = {
                { kind = "modem-boot", boot_epoch = 1699999950, uptime_s = 10 },
            },
            firmware = "NA",
            boot = 1700000000,
            uptime = 60,
            data = {},
        })
        assert.are.same({}, planned)
    end)
end)

describe("modem.plan_entries ordering and dedup", function()
    setup(function() fake.reset() end)

    it("lets the jsonl events override the legacy archive for boot and firmware", function()
        local planned = modem.plan_entries({
            events_text = table.concat({
                "2026-01-02T03:00:00+0000 modem-firmware fw0",
                "2026-01-02T03:00:00+0000 modem-boot 1699999000 (x) uptime=10",
                "",
            }, "\n"),
            events = {
                { kind = "modem-firmware", firmware = "fw1" },
                { kind = "modem-boot", boot_epoch = 1700000000, uptime_s = 60 },
            },
            firmware = "fw1",
            boot = 1700000000,
            uptime = 60,
            data = {},
        })
        assert.are.same({}, planned)
    end)

    it("compares bare firmware against a previously stored combined string", function()
        local planned = modem.plan_entries({
            events = {
                { kind = "modem-firmware", firmware = "fw2 (was fw1)" },
            },
            firmware = "fw2",
            data = {},
        })
        assert.are.same({}, planned)
    end)

    it("dedupes a multiline entry already logged in the legacy text", function()
        local planned = modem.plan_entries({
            events = {},
            events_text = "2026-01-02T03:00:00+0000 modem-log [2026-01-02 03:04:05 UTC] 1 lvl5 synthetic two\n",
            data = { LogTbl = {
                { time = "2026-01-02 03:04:05", id = "1", level = "5", text = "synthetic\ntwo" },
            } },
        })
        assert.are.same({}, planned)
    end)
end)

describe("modem.plan_entries firmware names with spaces", function()
    setup(function() fake.reset() end)

    it("does not re-plan a firmware name containing a space", function()
        local planned = modem.plan_entries({
            events = {
                { kind = "modem-firmware", firmware = "FW 1.2 beta" },
            },
            firmware = "FW 1.2 beta",
            data = {},
        })
        assert.are.same({}, planned)
    end)

    it("does not re-plan a spaced firmware name from the legacy text", function()
        local planned = modem.plan_entries({
            events = {},
            events_text = "2026-01-02T03:00:00+0000 modem-firmware FW 1.2 beta\n",
            firmware = "FW 1.2 beta",
            data = {},
        })
        assert.are.same({}, planned)
    end)
end)

describe("modem.poll_reachability", function()
    before_each(function() fake.reset() end)

    it("logs unreachable once and sets the down flag without any login", function()
        modem.poll_reachability()
        local stored = fake.files["/fake-line-log/events.jsonl"] or ""
        assert.truthy(stored:find('"kind":"modem-unreachable"', 1, true))
        assert.are.equal("", fake.files["/fake-tmp/line-log.modem-down"])
        assert.are.same({}, fake.popen_outputs)
        modem.poll_reachability()
        local again = fake.files["/fake-line-log/events.jsonl"] or ""
        local count = 0
        for _ in again:gmatch('"kind":"modem%-unreachable"') do count = count + 1 end
        assert.are.equal(1, count)
    end)
end)

describe("modem.pbkdf2_hex", function()
    setup(function() fake.reset() end)

    it("matches the selftest vector through the eco stub", function()
        assert.are.equal("55ac046e56e3089fec1691c22544b605", modem.pbkdf2_hex("passwd", "salt", 1, 16))
    end)
end)
