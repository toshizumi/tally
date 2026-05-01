-- Tally: カメラ使用 + ミーティング窓検出 → Slackステータス自動切替
-- Hammerspoon (https://www.hammerspoon.org) 用モジュール
-- 依存: tally_config.lua（同ディレクトリ）

local M = {}

local ok, config = pcall(require, "tally_config")
if not ok then
    hs.alert.show("tally_config.lua が見つかりません")
    return M
end

local POLL_INTERVAL = 3
local state = {
    inMeeting = false,
    currentApp = nil,
    paused = false,
    menubar = nil,
    timer = nil,
}

-- ───────────────────────── アプリ判別（通話中シグナル）─────────────────────────

-- ネイティブアプリ: 通話中ウィンドウの存在で判定（起動だけでは検知しない）
local function detectAppByWindow()
    -- Zoom: 「Zoom Meeting」ウィンドウは通話中のみ存在
    local zoom = hs.application.get("zoom.us") or hs.application.get("us.zoom.xos")
    if zoom then
        for _, w in ipairs(zoom:allWindows()) do
            local t = w:title() or ""
            if t == "Zoom Meeting" or t:find("Zoom Meeting") then
                return "zoom"
            end
        end
    end

    -- Microsoft Teams: 通話中はウィンドウタイトルに "Meeting" / "会議" / "通話" を含む
    -- (チャット画面のみは "Microsoft Teams" になる)
    local teams = hs.application.get("Microsoft Teams")
        or hs.application.get("com.microsoft.teams")
        or hs.application.get("com.microsoft.teams2")
    if teams then
        for _, w in ipairs(teams:allWindows()) do
            local t = w:title() or ""
            if t:find("Meeting") or t:find("会議") or t:find("通話") or t:find("Call with") then
                return "teams"
            end
        end
    end

    -- Webex: 通話中専用ウィンドウ
    local webex = hs.application.get("Webex")
        or hs.application.get("Cisco Webex Meetings")
        or hs.application.get("Webex Meetings")
    if webex then
        for _, w in ipairs(webex:allWindows()) do
            local t = w:title() or ""
            if t:find("Meeting") or t:find("会議") or t:find("Webex Meeting") then
                return "webex"
            end
        end
    end

    return nil
end

-- ChromeのタブURL/タイトルから通話中の Meet / Teams Web を判定
local function detectAppByChromeURL()
    if not hs.application.get("Google Chrome") then return nil end

    local script = [[
        tell application "Google Chrome"
            repeat with w in windows
                repeat with t in tabs of w
                    set theURL to URL of t as string
                    -- Meet 通話中: meet.google.com/xxx-xxxx-xxx (パスにハイフン)
                    if theURL contains "meet.google.com/" then
                        try
                            set AppleScript's text item delimiters to "meet.google.com/"
                            set parts to text items of theURL
                            set AppleScript's text item delimiters to ""
                            if (count of parts) > 1 then
                                set thePath to item 2 of parts
                                if thePath contains "-" then return "meet"
                            end if
                        end try
                    end if
                    -- Teams web 通話中
                    if theURL contains "teams.microsoft.com/" then
                        if theURL contains "meetup-join" or theURL contains "modern-calling" or theURL contains "meetingjoin" or theURL contains "/_#/conv" then
                            return "teams"
                        end if
                    end if
                    if theURL contains "teams.live.com/" then return "teams"
                end repeat
            end repeat
        end tell
        return ""
    ]]
    local ok, result = hs.osascript.applescript(script)
    if ok and type(result) == "string" and result ~= "" then
        return result
    end
    return nil
end

local function detectMeetingApp()
    return detectAppByWindow() or detectAppByChromeURL()
end

-- ───────────────────────── カメラ検知 ─────────────────────────

local function isCameraInUse()
    for _, cam in ipairs(hs.camera.allCameras()) do
        if cam:isInUse() then return true end
    end
    return false
end

-- ───────────────────────── Slack API ─────────────────────────

local function setSlackStatus(emoji, text)
    if not config.slackToken or config.slackToken == "" then
        print("[tally] slackToken 未設定")
        return
    end
    local body = hs.json.encode({
        profile = {
            status_text = text or "",
            status_emoji = emoji or "",
            status_expiration = 0,
        }
    })
    hs.http.asyncPost(
        "https://slack.com/api/users.profile.set",
        body,
        {
            ["Authorization"] = "Bearer " .. config.slackToken,
            ["Content-Type"] = "application/json; charset=utf-8",
        },
        function(httpStatus, respBody, _)
            if httpStatus ~= 200 then
                print(string.format("[tally] Slack API HTTP %d: %s", httpStatus, respBody or ""))
                return
            end
            local ok, parsed = pcall(hs.json.decode, respBody)
            if ok and parsed and parsed.ok == false then
                print("[tally] Slack API error: " .. (parsed.error or "unknown"))
            end
        end
    )
end

-- ───────────────────────── メニューバー ─────────────────────────

local function updateMenubarTitle()
    if not state.menubar then return end
    if state.paused then
        state.menubar:setTitle("⏸")
    elseif state.inMeeting then
        state.menubar:setTitle("🔴")
    else
        state.menubar:setTitle("🟢")
    end
end

local function buildMenu()
    local statusLine
    if state.paused then
        statusLine = "状態: 一時停止中"
    elseif state.inMeeting then
        statusLine = "状態: 通話中 (" .. (state.currentApp or "不明") .. ")"
    else
        statusLine = "状態: 待機中"
    end
    return {
        { title = statusLine, disabled = true },
        { title = "-" },
        {
            title = state.paused and "再開" or "一時停止",
            fn = function()
                state.paused = not state.paused
                if state.paused then
                    setSlackStatus("", "")
                end
                updateMenubarTitle()
            end,
        },
        {
            title = "設定を再読込",
            fn = function() M.reload() end,
        },
        { title = "-" },
        {
            title = "終了",
            fn = function() M.stop() end,
        },
    }
end

-- ───────────────────────── メインループ ─────────────────────────

local function tick()
    if state.paused then return end

    -- 通話中シグナル: ウィンドウ/URL検出 OR カメラON
    local detectedApp = detectMeetingApp()
    local cameraOn = isCameraInUse()
    local nowInMeeting = (detectedApp ~= nil) or cameraOn
    local nowApp = detectedApp  -- nil ならフォールバック判定でも特定不能

    local changed = (nowInMeeting ~= state.inMeeting) or (nowApp ~= state.currentApp)
    if not changed then return end

    state.inMeeting = nowInMeeting
    state.currentApp = nowApp

    if nowInMeeting then
        local s = (nowApp and config.statusByApp[nowApp]) or config.defaultStatus
        setSlackStatus(s.emoji, s.text)
    else
        setSlackStatus("", "")
    end

    updateMenubarTitle()
    if state.menubar then state.menubar:setMenu(buildMenu) end
end

-- ───────────────────────── ライフサイクル ─────────────────────────

function M.start()
    if state.timer then state.timer:stop() end
    state.menubar = state.menubar or hs.menubar.new()
    state.menubar:setMenu(buildMenu)
    updateMenubarTitle()
    state.timer = hs.timer.new(POLL_INTERVAL, tick)
    state.timer:start()
    print("[tally] started")
end

function M.stop()
    if state.timer then state.timer:stop(); state.timer = nil end
    if state.menubar then state.menubar:delete(); state.menubar = nil end
    setSlackStatus("", "")
    print("[tally] stopped")
end

function M.reload()
    M.stop()
    package.loaded["tally_config"] = nil
    package.loaded["tally"] = nil
    hs.reload()
end

return M
