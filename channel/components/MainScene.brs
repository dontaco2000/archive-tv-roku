' Archive TV for Roku (standalone): no server. The lineup (show lists per channel) is baked into the
' package; the schedule is worked out here from the clock (a day-seeded shuffle), and the Roku plays the
' Internet Archive mp4 directly, seeking to the live position.

sub init()
    m.top.backgroundURI = ""
    m.top.backgroundColor = "0x000000FF"
    m.video = m.top.findNode("video")
    m.standby = m.top.findNode("standby")
    m.banner = m.top.findNode("banner")
    m.guide = m.top.findNode("guide")
    m.menu = m.top.findNode("menu")
    m.wx = m.top.findNode("wx")
    m.wxOn = false
    m.wxData = invalid
    m.wxErr = ""
    m.reg = CreateObject("roRegistrySection", "archivetv")
    m.channels = []
    m.idx = 0
    m.cur = invalid
    m.curStop = 0
    m.guideOpen = false
    m.menuOpen = false
    m.prevIdx = -1
    m.gTop = 0
    m.gSel = 0
    m.gCol = 0
    m.gRows = []
    m.gNow = 0
    m.errors = 0
    m.pendingTune = false
    m.stuckId = ""
    m.stuckCount = 0
    m.errId = ""
    m.bad = {}
    m.pools = {}
    m.poolOrder = []
    m.days = {}
    m.dayKeys = []

    loadSettings()
    m.video.observeField("state", "onVideoState")
    m.top.findNode("bannerTimer").observeField("fire", "onBannerTimer")
    m.top.findNode("retryTimer").observeField("fire", "onRetry")
    m.top.findNode("tuneTimer").observeField("fire", "onTuneTimer")
    m.top.findNode("stuckTimer").observeField("fire", "onStuck")
    m.top.findNode("tickTimer").observeField("fire", "onTick")
    m.top.findNode("focusTimer").observeField("fire", "onFocusGuard")
    m.top.findNode("focusTimer").control = "start"

    loadChannels()
    m.top.setFocus(true)
    m.remote = invalid
    remoteStart()
end sub

' ---------- lineup + schedule ----------

sub loadChannels()
    txt = ReadAsciiFile("pkg:/data/channels.txt")
    for each ln in txt.split(chr(10))
        p = ln.trim().split("|")
        if p.count() >= 3 then m.channels.push({ ch: p[0].toInt(), name: p[1], genre: p[2] })
    end for
    if m.channels.count() = 0 then
        setStandby("NO CHANNELS", "This build has no channel data.")
        return
    end if
    last = m.reg.Read("last")
    m.idx = 0
    if last <> "" then
        n = last.toInt()
        for i = 0 to m.channels.count() - 1
            if m.channels[i].ch = n then m.idx = i
        end for
    end if
    m.top.findNode("tickTimer").control = "start"
    if isLocked(m.channels[m.idx].ch) then m.idx = nextIdx(1)
    tuneIdx(m.idx)
end sub

' pool of a channel: arrays of ids / durations / titles (kept for the last 4 channels used)
function getPool(n as integer) as object
    k = n.toStr()
    if m.pools[k] <> invalid then return m.pools[k]
    pool = { ids: [], durs: [], titles: [], asps: [] }
    txt = ReadAsciiFile("pkg:/data/" + k + ".tsv")
    for each ln in txt.split(chr(10))
        f = ln.split(chr(9))
        if f.count() >= 3 then
            pool.ids.push(f[0])
            pool.durs.push(f[1].toInt())
            pool.titles.push(f[2].trim())
            a = 133
            if f.count() >= 4 then a = f[3].toInt()
            if a < 50 then a = 133
            pool.asps.push(a)
        end if
    end for
    m.pools[k] = pool
    m.poolOrder.push(k)
    if m.poolOrder.count() > 4 then
        m.pools.delete(m.poolOrder.shift())
    end if
    return pool
end function

' local clock: { epoch (UTC s), sod (seconds into the local day), key (yyyymmdd) }
function clockNow(addDays as integer) as object
    d = CreateObject("roDateTime")
    epoch = d.AsSeconds()
    if addDays <> 0 then d.FromSeconds(epoch + addDays * 86400)
    d.ToLocalTime()
    sod = d.GetHours() * 3600 + d.GetMinutes() * 60 + d.GetSeconds()
    key = d.GetYear() * 10000 + d.GetMonth() * 100 + d.GetDayOfMonth()
    return { epoch: epoch, sod: sod, key: key }
end function

' schedule of channel n for the local day [addDays] from today: array of { s, e, i } (abs epoch start/end, pool index)
function getDay(n as integer, addDays as integer) as object
    c = clockNow(addDays)
    ck = n.toStr() + "-" + c.key.toStr()
    if m.days[ck] <> invalid then return m.days[ck]
    pool = getPool(n)
    cnt = pool.ids.count()
    order = []
    for i = 0 to cnt - 1
        if m.wrong[n.toStr() + "|" + pool.ids[i]] <> true then order.push(i)
    end for
    if order.count() = 0 then
        for i = 0 to cnt - 1
            order.push(i)
        end for
    end if
    cnt = order.count()
    ' Park-Miller shuffle, seeded by channel + date
    mm = CDbl(2147483647)
    mul = CDbl(16807)
    seed = CDbl((c.key mod 1000003) * 31 + n * 7919 + 1)
    for i = cnt - 1 to 1 step -1
        seed = seed * mul
        seed = seed - mm * Int(seed / mm)
        j = Int(seed / mm * (i + 1))
        t = order[i]
        order[i] = order[j]
        order[j] = t
    end for
    base = clockNow(0)
    dayStart = base.epoch - base.sod + addDays * 86400
    slots = []
    t = 0
    p = 0
    while t < 86400 and cnt > 0
        i = order[p mod cnt]
        dur = pool.durs[i]
        if dur < 1 then dur = 1
        e = t + dur
        if e > 86400 then e = 86400
        slots.push({ s: dayStart + t, e: dayStart + e, i: i })
        t = t + dur
        p = p + 1
    end while
    m.days[ck] = slots
    m.dayKeys.push(ck)
    if m.dayKeys.count() > 6 then m.days.delete(m.dayKeys.shift())
    return slots
end function

' index of the slot airing at epoch [now]
function findSlot(slots as object, now as integer) as integer
    for k = 0 to slots.count() - 1
        if slots[k].e > now then return k
    end for
    return slots.count() - 1
end function

' ids are stored URL-encoded in the baked data
function urlFor(id as string) as string
    return "https://archive.org/download/" + id
end function

' ---------- tuning ----------

sub tuneIdx(i as integer)
    n = m.channels.count()
    if n = 0 then return
    ti = (i + n) mod n
    tc = m.channels[ti].ch
    if isLocked(tc) and m.unlocked[tc.toStr()] <> true then
        openPin("verify", "tune:" + ti.toStr())
        return
    end if
    if m.idx <> ti then m.prevIdx = m.idx
    m.idx = ti
    ch = m.channels[m.idx]
    m.reg.Write("last", ch.ch.toStr())
    m.reg.Flush()
    m.top.findNode("bnLogo").uri = "pkg:/images/logos/" + ch.ch.toStr() + ".png"
    m.top.findNode("sbLogo").uri = "pkg:/images/logos/" + ch.ch.toStr() + ".png"
    m.top.findNode("stuckTimer").control = "stop"
    m.top.findNode("retryTimer").control = "stop"
    if ch.ch = 51 then
        m.pendingTune = false
        m.top.findNode("tuneTimer").control = "stop"
        wxStart()
        return
    end if
    wxStop()
    setStandby("STAND BY...", ch.ch.toStr() + "  " + ch.name)
    ' flipping fast: stop what was loading and only start the channel you settle on (0.6 s after the last flip);
    ' states from the stopped stream must not count against the new channel's file
    m.pendingTune = true
    m.video.control = "stop"
    m.top.findNode("tuneTimer").control = "stop"
    m.top.findNode("tuneTimer").control = "start"
end sub

sub onTuneTimer()
    m.pendingTune = false
    playNow()
end sub

' nothing started playing 20 s after play: ask again; a file that never starts three times in a row is marked bad
sub onStuck()
    if m.wxOn = true or m.pendingTune = true then return
    id = ""
    if m.cur <> invalid then id = m.cur.id
    if id = m.stuckId then m.stuckCount = m.stuckCount + 1 else m.stuckCount = 1
    m.stuckId = id
    print "stuck on "; id; " x"; m.stuckCount
    if m.stuckCount >= 3 and id <> "" then
        m.bad[id] = true
        m.stuckCount = 0
    end if
    playNow()
end sub

sub playNow()
    ch = m.channels[m.idx]
    pool = getPool(ch.ch)
    if pool.ids.count() = 0 then
        setStandby("NO SIGNAL", "Nothing on this channel.")
        return
    end if
    cn = clockNow(0)
    now = cn.epoch
    slots = getDay(ch.ch, 0)
    k = findSlot(slots, now)
    sl = slots[k]
    offset = now - sl.s
    ' skip shows this Roku could not play: start the next good one from its beginning
    tries = 0
    while m.bad[pool.ids[sl.i]] = true and tries < 20
        k = k + 1
        tries = tries + 1
        if k >= slots.count() then
            slots = getDay(ch.ch, 1)
            k = 0
        end if
        sl = slots[k]
        offset = 0
    end while
    nx = invalid
    if k + 1 < slots.count() then
        nx = slots[k + 1]
    else
        d1 = getDay(ch.ch, 1)
        if d1.count() > 0 then nx = d1[0]
    end if
    id = pool.ids[sl.i]
    m.cur = { id: id, title: pool.titles[sl.i], nextTitle: "", nextStart: 0, asp: pool.asps[sl.i] }
    if nx <> invalid then
        m.cur.nextTitle = pool.titles[nx.i]
        m.cur.nextStart = nx.s
    end if
    m.curStop = sl.e
    c = CreateObject("roSGNode", "ContentNode")
    c.url = urlFor(id)
    c.streamFormat = "mp4"
    c.title = m.cur.title
    c.PlayStart = offset
    m.video.content = c
    m.video.control = "play"
    m.top.findNode("stuckTimer").control = "stop"
    m.top.findNode("stuckTimer").control = "start"
    print "play ch"; ch.ch; " "; m.cur.title; " offset="; offset
end sub

' every 5 s: when the show's scheduled end has passed, move on to what is airing now
sub onTick()
    sleepTick()
    wxTick()
    remotePush()
    if m.curStop > 0 and not m.guideOpen then
        cn = clockNow(0)
        if cn.epoch >= m.curStop then playNow()
    end if
end sub

sub onVideoState()
    s = m.video.state
    print "video state: "; s
    m.top.setFocus(true)
    if m.pendingTune = true then return
    if s = "playing" then
        m.errors = 0
        m.stuckCount = 0
        m.top.findNode("stuckTimer").control = "stop"
        m.standby.visible = false
        m.top.setFocus(true)
        showBanner()
    else if s = "finished" then
        if m.wxOn = true then
            m.video.control = "play"
        else
            playNow()
        end if
    else if s = "error" and m.wxOn = true then
        m.top.findNode("retryTimer").control = "start"
    else if s = "error" then
        id = ""
        if m.cur <> invalid then id = m.cur.id
        if id = m.errId then m.errors = m.errors + 1 else m.errors = 1
        m.errId = id
        print "video error: "; m.video.errorMsg; " code="; m.video.errorCode; " id="; id
        if m.errors >= 2 and id <> "" then
            m.bad[id] = true
            m.errors = 0
        end if
        setStandby("STAND BY...", "Problem with this show. Trying again...")
        m.top.findNode("retryTimer").control = "start"
    end if
end sub

sub onRetry()
    if m.wxOn = true then
        m.video.control = "play"
        return
    end if
    playNow()
end sub

sub setStandby(a as string, b as string)
    m.standby.visible = true
    m.top.findNode("sbText").text = a
    m.top.findNode("sbSub").text = b
end sub

' the system video player keeps taking the remote keys (star = Roku Options panel): take them back every second
sub onFocusGuard()
    wxClockTick()
    if m.top.dialog <> invalid then return
    if not m.top.hasFocus() then m.top.setFocus(true)
end sub

' ---------- saved settings (registry): favorites, hidden channels, locked channels, PIN, wrong shows ----------

function loadSet(name as string) as object
    aa = {}
    txt = m.reg.Read(name)
    if txt <> "" then
        for each p in txt.split(",")
            if p <> "" then aa[p] = true
        end for
    end if
    return aa
end function

sub saveSet(name as string, aa as object)
    out = ""
    for each k in aa
        if aa[k] = true then
            if out <> "" then out = out + ","
            out = out + k
        end if
    end for
    m.reg.Write(name, out)
    m.reg.Flush()
end sub

sub loadSettings()
    m.fav = loadSet("fav")
    m.hid = loadSet("hid")
    m.lck = loadSet("lock")
    m.favOnly = (m.reg.Read("favonly") = "1")
    m.unlocked = {}
    m.wrong = {}
    txt = m.reg.Read("wrong")
    if txt <> "" then
        for each p in txt.split(chr(10))
            if p <> "" then m.wrong[p] = true
        end for
    end if
    m.sleepAt = 0
    m.sleepMin = 0
    m.sleepWarned = false
    m.pinBuf = ""
    m.pinMode = ""
    m.pinAfter = ""
    m.mStack = []
end sub

function isFav(n as integer) as boolean
    return m.fav[n.toStr()] = true
end function

function isHidden(n as integer) as boolean
    return m.hid[n.toStr()] = true
end function

function isLocked(n as integer) as boolean
    return m.lck[n.toStr()] = true
end function

' next channel index when surfing up (+1) / down (-1): skips hidden channels, locked ones (until unlocked), and
' non-favorites in favorites-only mode
function nextIdx(dir as integer) as integer
    n = m.channels.count()
    i = m.idx
    for t = 1 to n
        i = (i + dir + n) mod n
        c = m.channels[i].ch
        ok = not isHidden(c)
        if ok and isLocked(c) and m.unlocked[c.toStr()] <> true then ok = false
        if ok and m.favOnly and not isFav(c) then ok = false
        if ok then return i
    end for
    return (m.idx + dir + n) mod n
end function

' ---------- the menu ----------

sub openMenu()
    m.menuOpen = true
    m.mStack = []
    buildScreen("root", 0)
    m.mSel = 0
    m.mTop = 0
    drawMenu()
    m.menu.visible = true
end sub

sub closeMenu()
    m.menuOpen = false
    m.menu.visible = false
    m.mStack = []
end sub

function sleepLabel() as string
    if m.sleepMin = 0 then return "Off"
    return m.sleepMin.toStr() + " min"
end function

function cutText(t as string, n as integer) as string
    if Len(t) <= n then return t
    return Left(t, n - 2) + ".."
end function

sub buildScreen(name as string, arg as integer)
    m.mScreen = name
    m.mArg = arg
    labels = []
    tags = []
    title = "ARCHIVE TV  SETTINGS"
    if name = "root" then
        cur = m.channels[m.idx].ch
        labels.push("Channel guide") : tags.push("guide")
        labels.push("Info banner") : tags.push("info")
        labels.push("Last channel") : tags.push("last")
        if isFav(cur) then
            labels.push("Remove channel " + cur.toStr() + " from favorites")
        else
            labels.push("Add channel " + cur.toStr() + " to favorites")
        end if
        tags.push("fav")
        if m.favOnly then
            labels.push("Surf: favorites only")
        else
            labels.push("Surf: all channels")
        end if
        tags.push("favonly")
        labels.push("On Demand") : tags.push("od")
        labels.push("Sleep timer: " + sleepLabel()) : tags.push("sleep")
        labels.push("Hide / show channels") : tags.push("hide")
        labels.push("Parental lock") : tags.push("lock")
        labels.push("Wrong show here (hide it)") : tags.push("wrong")
        zl = wxZip()
        if zl = "" then zl = "(not set)"
        labels.push("Weather ZIP: " + zl) : tags.push("zip")
        labels.push("Phone remote") : tags.push("remote")
        labels.push("About / disclaimer") : tags.push("about")
        labels.push("Close menu") : tags.push("close")
    else if name = "odch" then
        title = "ON DEMAND  -  PICK A CHANNEL"
        labels.push("Search shows...") : tags.push("search")
        for i = 0 to m.channels.count() - 1
            c = m.channels[i]
            if not isHidden(c.ch) then
                labels.push(c.ch.toStr() + "  " + c.name) : tags.push(c.ch.toStr())
            end if
        end for
    else if name = "odsearch" then
        title = "SEARCH: " + m.query
        q = LCase(m.query)
        for each c in m.channels
            if not isHidden(c.ch) and labels.count() < 80 then
                pool = getPool(c.ch)
                for i = 0 to pool.ids.count() - 1
                    if labels.count() < 80 and Instr(1, LCase(pool.titles[i]), q) > 0 then
                        labels.push(c.ch.toStr() + "  " + cutText(pool.titles[i], 32)) : tags.push(c.ch.toStr() + ":" + i.toStr())
                    end if
                end for
            end if
        end for
        if labels.count() = 0 then
            labels.push("No matches") : tags.push("none")
        end if
    else if name = "odprog" then
        title = "ON DEMAND  -  " + chanName(arg)
        pool = getPool(arg)
        for i = 0 to pool.ids.count() - 1
            labels.push(cutText(pool.titles[i], 36)) : tags.push(i.toStr())
        end for
    else if name = "hide" then
        title = "HIDE / SHOW CHANNELS"
        for i = 0 to m.channels.count() - 1
            c = m.channels[i]
            mark = "[on]      "
            if isHidden(c.ch) then mark = "[HIDDEN]  "
            labels.push(mark + c.ch.toStr() + "  " + c.name) : tags.push(c.ch.toStr())
        end for
    else if name = "lockch" then
        title = "PARENTAL LOCK"
        labels.push("Change PIN") : tags.push("pin")
        labels.push("Remove PIN and unlock everything") : tags.push("rmpin")
        for i = 0 to m.channels.count() - 1
            c = m.channels[i]
            mark = "[open]    "
            if isLocked(c.ch) then mark = "[LOCKED]  "
            labels.push(mark + c.ch.toStr() + "  " + c.name) : tags.push(c.ch.toStr())
        end for
    end if
    m.mTitle = title
    m.mItems = labels
    m.mTags = tags
end sub

function chanName(n as integer) as string
    for each c in m.channels
        if c.ch = n then return c.name
    end for
    return ""
end function

sub drawMenu()
    m.menu.removeChildrenIndex(m.menu.getChildCount(), 0)
    if m.mScreen = "pin" then
        drawPin()
        return
    end if
    if m.mScreen = "qr" then
        drawQr()
        return
    end if
    if m.mScreen = "about" then
        drawAbout()
        return
    end if
    rows = 7
    n = m.mItems.count()
    if m.mSel < m.mTop then m.mTop = m.mSel
    if m.mSel > m.mTop + rows - 1 then m.mTop = m.mSel - rows + 1
    m.menu.appendChild(mkRect(300, 100, 680, 520, "0x0A0A3AF0"))
    m.menu.appendChild(mkLabel(330, 112, 620, 50, m.mTitle, "0xFFD400FF"))
    for r = 0 to rows - 1
        i = m.mTop + r
        if i < n then
            y = 170 + r * 58
            col = "0xFFFFFFFF"
            if i = m.mSel then
                m.menu.appendChild(mkRect(320, y, 640, 52, "0xFFD400FF"))
                col = "0x000000FF"
            end if
            m.menu.appendChild(mkLabel(340, y, 600, 52, m.mItems[i], col))
        end if
    end for
    m.menu.appendChild(mkLabel(330, 574, 620, 36, "OK select    BACK return    " + (m.mSel + 1).toStr() + " / " + n.toStr(), "0xB0B0D0FF"))
end sub

' rebuild the current screen but keep the cursor where it was
sub refreshScreen()
    sel = m.mSel
    top = m.mTop
    buildScreen(m.mScreen, m.mArg)
    m.mSel = sel
    m.mTop = top
    if m.mSel >= m.mItems.count() then m.mSel = m.mItems.count() - 1
    drawMenu()
end sub

sub pushScreen(name as string, arg as integer)
    m.mStack.push({ name: m.mScreen, arg: m.mArg, sel: m.mSel, top: m.mTop })
    buildScreen(name, arg)
    m.mSel = 0
    m.mTop = 0
    drawMenu()
end sub

sub popScreen()
    if m.mStack.count() = 0 then
        closeMenu()
        return
    end if
    p = m.mStack.pop()
    buildScreen(p.name, p.arg)
    m.mSel = p.sel
    m.mTop = p.top
    drawMenu()
end sub

sub menuPick()
    tag = m.mTags[m.mSel]
    if m.mScreen = "root" then
        if tag = "guide" then
            closeMenu()
            openGuide()
        else if tag = "info" then
            closeMenu()
            showBanner()
        else if tag = "last" then
            closeMenu()
            if m.prevIdx >= 0 then tuneIdx(m.prevIdx)
        else if tag = "fav" then
            c = m.channels[m.idx].ch.toStr()
            if m.fav[c] = true then m.fav.delete(c) else m.fav[c] = true
            saveSet("fav", m.fav)
            refreshScreen()
        else if tag = "favonly" then
            m.favOnly = not m.favOnly
            if m.favOnly then m.reg.Write("favonly", "1") else m.reg.Write("favonly", "0")
            m.reg.Flush()
            refreshScreen()
        else if tag = "od" then
            pushScreen("odch", 0)
        else if tag = "sleep" then
            cycleSleep()
            refreshScreen()
        else if tag = "hide" then
            pushScreen("hide", 0)
        else if tag = "lock" then
            if m.reg.Read("pin") = "" then
                openPin("set1", "lockmgr")
            else
                openPin("verify", "lockmgr")
            end if
        else if tag = "zip" then
            askZip()
        else if tag = "remote" then
            pushScreen("qr", 0)
        else if tag = "about" then
            pushScreen("about", 0)
        else if tag = "wrong" then
            if m.wxOn <> true then hideWrongShow()
        else if tag = "close" then
            closeMenu()
        end if
    else if m.mScreen = "odch" then
        if tag = "search" then
            openSearch()
        else
            pushScreen("odprog", tag.toInt())
        end if
    else if m.mScreen = "odsearch" then
        if tag <> "none" then
            p = tag.split(":")
            playOnDemand(p[0].toInt(), p[1].toInt())
        end if
    else if m.mScreen = "odprog" then
        playOnDemand(m.mArg, tag.toInt())
    else if m.mScreen = "hide" then
        if m.hid[tag] = true then m.hid.delete(tag) else m.hid[tag] = true
        saveSet("hid", m.hid)
        refreshScreen()
    else if m.mScreen = "lockch" then
        if tag = "pin" then
            openPin("set1", "lockmgr")
        else if tag = "rmpin" then
            m.reg.Delete("pin")
            m.lck = {}
            saveSet("lock", m.lck)
            m.unlocked = {}
            popScreen()
        else
            if m.lck[tag] = true then m.lck.delete(tag) else m.lck[tag] = true
            m.unlocked.delete(tag)
            saveSet("lock", m.lck)
            refreshScreen()
        end if
    end if
end sub

function menuKey(key as string) as boolean
    if m.mScreen = "pin" then return pinKey(key)
    n = m.mItems.count()
    if n = 0 then
        if key = "back" or key = "OK" then popScreen()
        return true
    end if
    if key = "up" then
        m.mSel = (m.mSel + n - 1) mod n
        drawMenu()
    else if key = "down" then
        m.mSel = (m.mSel + 1) mod n
        drawMenu()
    else if key = "left" then
        m.mSel = m.mSel - 7
        if m.mSel < 0 then m.mSel = 0
        drawMenu()
    else if key = "right" then
        m.mSel = m.mSel + 7
        if m.mSel > n - 1 then m.mSel = n - 1
        drawMenu()
    else if key = "OK" then
        menuPick()
    else if key = "back" then
        popScreen()
    end if
    return true
end function

' ---------- sleep timer ----------

sub cycleSleep()
    opts = [0, 15, 30, 60, 90, 120]
    k = 0
    for i = 0 to opts.count() - 1
        if opts[i] = m.sleepMin then k = i
    end for
    k = (k + 1) mod opts.count()
    m.sleepMin = opts[k]
    m.sleepWarned = false
    if m.sleepMin = 0 then
        m.sleepAt = 0
    else
        m.sleepAt = clockNow(0).epoch + m.sleepMin * 60
    end if
end sub

' called every 5 s
sub sleepTick()
    if m.sleepAt = 0 then return
    left = m.sleepAt - clockNow(0).epoch
    if left <= 0 then
        m.video.control = "stop"
        m.top.quit = true
    else if left <= 25 then
        m.sleepWarned = true
        m.top.findNode("bnCh").text = "SLEEP TIMER"
        m.top.findNode("bnTitle").text = "Going to sleep in " + left.toStr() + " seconds"
        m.top.findNode("bnNext").text = "Press any button to keep watching"
        m.banner.visible = true
        tm = m.top.findNode("bannerTimer")
        tm.control = "stop"
        tm.control = "start"
    end if
end sub

' ---------- wrong show (hide the show that is on, on this channel only) ----------

sub hideWrongShow()
    if m.cur = invalid then return
    k = m.channels[m.idx].ch.toStr() + "|" + m.cur.id
    m.wrong[k] = true
    out = ""
    for each w in m.wrong
        if out <> "" then out = out + chr(10)
        out = out + w
    end for
    m.reg.Write("wrong", out)
    m.reg.Flush()
    m.days = {}
    m.dayKeys = []
    closeMenu()
    playNow()
end sub

' ---------- On Demand: play one show from its start; live TV resumes when it ends ----------

sub playOnDemand(chnum as integer, poolIdx as integer)
    if isLocked(chnum) and m.unlocked[chnum.toStr()] <> true then
        openPin("verify", "od:" + chnum.toStr() + ":" + poolIdx.toStr())
        return
    end if
    closeMenu()
    for i = 0 to m.channels.count() - 1
        if m.channels[i].ch = chnum then m.idx = i
    end for
    m.reg.Write("last", chnum.toStr())
    m.reg.Flush()
    pool = getPool(chnum)
    id = pool.ids[poolIdx]
    m.top.findNode("bnLogo").uri = "pkg:/images/logos/" + chnum.toStr() + ".png"
    m.top.findNode("sbLogo").uri = "pkg:/images/logos/" + chnum.toStr() + ".png"
    m.cur = { id: id, title: pool.titles[poolIdx], nextTitle: "", nextStart: 0, asp: pool.asps[poolIdx] }
    m.curStop = 0
    setStandby("ON DEMAND", pool.titles[poolIdx])
    c = CreateObject("roSGNode", "ContentNode")
    c.url = urlFor(id)
    c.streamFormat = "mp4"
    c.title = m.cur.title
    c.PlayStart = 0
    m.video.content = c
    m.video.control = "play"
    print "on demand ch"; chnum; " "; m.cur.title
end sub

' ---------- parental PIN: four presses of the arrow keys / OK ----------

sub openPin(mode as string, after as string)
    m.mScreen = "pin"
    m.pinMode = mode
    m.pinAfter = after
    m.pinBuf = ""
    m.pinFirst = ""
    m.menuOpen = true
    drawMenu()
    m.menu.visible = true
end sub

sub drawPin()
    m.menu.appendChild(mkRect(340, 150, 600, 380, "0x0A0A3AF0"))
    t = "ENTER PIN"
    if m.pinMode = "set1" then t = "CHOOSE A PIN"
    if m.pinMode = "set2" then t = "CONFIRM THE PIN"
    m.menu.appendChild(mkLabel(370, 165, 540, 50, t, "0xFFD400FF"))
    dots = ""
    for i = 1 to 4
        if i <= Len(m.pinBuf) then dots = dots + "O  " else dots = dots + "-  "
    end for
    m.menu.appendChild(mkLabel(370, 260, 540, 80, dots, "0xFFFFFFFF"))
    m.menu.appendChild(mkLabel(370, 380, 540, 36, "Press 4 of: up, down, left, right, OK", "0xB0B0D0FF"))
    m.menu.appendChild(mkLabel(370, 420, 540, 36, "BACK to cancel", "0xB0B0D0FF"))
    if m.pinMsg <> invalid and m.pinMsg <> "" then m.menu.appendChild(mkLabel(370, 470, 540, 36, m.pinMsg, "0xFF8080FF"))
end sub

function pinKey(key as string) as boolean
    ch = ""
    if key = "up" then ch = "u"
    if key = "down" then ch = "d"
    if key = "left" then ch = "l"
    if key = "right" then ch = "r"
    if key = "OK" then ch = "k"
    m.pinMsg = ""
    if key = "back" then
        pinCancel()
        return true
    end if
    if ch = "" then return true
    m.pinBuf = m.pinBuf + ch
    if Len(m.pinBuf) < 4 then
        drawMenu()
        return true
    end if
    entered = m.pinBuf
    m.pinBuf = ""
    if m.pinMode = "set1" then
        m.pinFirst = entered
        m.pinMode = "set2"
    else if m.pinMode = "set2" then
        if entered = m.pinFirst then
            m.reg.Write("pin", entered)
            m.reg.Flush()
            pinDone()
            return true
        else
            m.pinMsg = "PINs did not match. Start again."
            m.pinMode = "set1"
        end if
    else
        if entered = m.reg.Read("pin") then
            pinDone()
            return true
        else
            m.pinMsg = "Wrong PIN."
        end if
    end if
    drawMenu()
    return true
end function

sub pinCancel()
    m.pinMode = ""
    m.menu.removeChildrenIndex(m.menu.getChildCount(), 0)
    if m.mStack.count() > 0 or m.pinAfter = "lockmgr" then
        m.mScreen = "root"
        buildScreen("root", 0)
        drawMenu()
    else
        closeMenu()
    end if
end sub

sub pinDone()
    a = m.pinAfter
    m.pinMode = ""
    if a = "lockmgr" then
        m.mStack = [{ name: "root", arg: 0, sel: 0, top: 0 }]
        buildScreen("lockch", 0)
        m.mSel = 0
        m.mTop = 0
        drawMenu()
    else if Left(a, 5) = "tune:" then
        i = Mid(a, 6).toInt()
        closeMenu()
        m.unlocked[m.channels[i].ch.toStr()] = true
        tuneIdx(i)
    else if Left(a, 3) = "od:" then
        p = Mid(a, 4).split(":")
        m.unlocked[p[0]] = true
        playOnDemand(p[0].toInt(), p[1].toInt())
    else
        closeMenu()
    end if
end sub

' ---------- search: Roku's on-screen keyboard (arrow keys + OK) ----------

sub openSearch()
    d = CreateObject("roSGNode", "StandardKeyboardDialog")
    d.title = "Search On Demand"
    d.message = ["Type part of a show title,", "then choose Search."]
    d.buttons = ["Search", "Cancel"]
    d.observeFieldScoped("buttonSelected", "onSearchButton")
    m.kbd = d
    m.top.dialog = d
end sub

sub onSearchButton()
    d = m.kbd
    pick = d.buttonSelected
    q = d.text
    d.close = true
    m.kbd = invalid
    m.top.setFocus(true)
    q = q.trim()
    if pick = 0 and q <> "" then
        m.query = q
        pushScreen("odsearch", 0)
    end if
end sub

' ---------- Cumulus weather channel (channel 51): port of the Archive TV app's cumulus_weather.dart ----------
' Drawn on the original's 640x480 canvas, scaled x1.5 into a centred 4:3 frame (960x720 at x=160). Header band
' (wordmark, clock, title box, date + tab strip) over four screens (NOW, HOURLY, TODAY, EXTENDED, plus ALERTS when
' there are any) that hold 9 s and slide left over 1 s. Data: ZIP -> Open-Meteo (+ NWS alerts) in WeatherTask.

function wxZip() as string
    return m.reg.Read("zip")
end function

function wxText(c as integer) as string
    if c = 0 then return "Sunny"
    if c = 1 then return "Mostly Sunny"
    if c = 2 then return "Partly Cloudy"
    if c = 3 then return "Cloudy"
    if c = 45 or c = 48 then return "Fog"
    if (c >= 51 and c <= 57) then return "Drizzle"
    if c = 61 or c = 63 or c = 66 or c = 80 or c = 81 then return "Rain"
    if c = 65 or c = 67 or c = 82 then return "Heavy Rain"
    if c = 71 or c = 73 or c = 75 or c = 77 or c = 85 or c = 86 then return "Snow"
    if c = 95 or c = 96 or c = 99 then return "T-Storms"
    return "Unknown"
end function

function wxCondition(code as integer, day as boolean) as string
    if not day and code <= 1 then
        if code = 0 then return "Clear"
        return "Mostly Clear"
    end if
    return wxText(code)
end function

function wxIconKey(code as integer, day as boolean) as string
    sfx = "_n"
    if day then sfx = "_d"
    if code = 0 then return "clear" + sfx
    if code = 1 then return "mclear" + sfx
    if code = 2 then return "partly" + sfx
    if code = 45 or code = 48 then return "fog"
    if code = 65 or code = 67 or code = 82 then return "heavy"
    if code = 71 or code = 73 or code = 75 or code = 77 or code = 85 or code = 86 then return "snow"
    if code = 95 or code = 96 or code = 99 then return "thunder"
    if (code >= 51 and code <= 57) or code = 61 or code = 63 or code = 66 or code = 80 or code = 81 then return "rain"
    return "cloud"
end function

function wxRnd(v as dynamic) as integer
    if v < 0 then return -Int(-v + 0.5)
    return Int(v + 0.5)
end function

function wxDeg(v as dynamic) as string
    return wxRnd(v).toStr() + chr(176)
end function

function wxCompass(d as dynamic) as string
    names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    return names[Int(((d mod 360) / 45) + 0.5) mod 8]
end function

function wxLocal(epoch as integer) as object
    d = CreateObject("roDateTime")
    d.FromSeconds(epoch)
    d.ToLocalTime()
    return d
end function

function wxHm(d as object) as string
    h = d.GetHours() mod 12
    if h = 0 then h = 12
    mn = d.GetMinutes()
    s = mn.toStr()
    if mn < 10 then s = "0" + s
    return h.toStr() + ":" + s
end function

function wxAp(d as object) as string
    if d.GetHours() < 12 then return "AM"
    return "PM"
end function

function wxTime(epoch as dynamic) as string
    if epoch = invalid then return "--"
    d = wxLocal(epoch)
    return wxHm(d) + " " + wxAp(d)
end function

function wxMonth(d as object) as string
    names = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
    return names[d.GetMonth() - 1]
end function

function wxDay(d as object) as string
    names = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
    return names[d.GetDayOfWeek()]
end function

' ---------- drawing helpers (640x480 coordinates, scaled x1.5) ----------

sub wxInit()
    if m.wxF <> invalid then return
    f = {}
    sizes = { s: 21, b: 36, h: 72 }
    for each k in sizes
        n = CreateObject("roSGNode", "Font")
        n.uri = "pkg:/fonts/LiberationSans-Regular.ttf"
        n.size = sizes[k]
        f[k] = n
    end for
    m.wxF = f
    m.wc = { navy: "0x101A5CFF", dark: "0x0B1348FF", line: "0x05092AFF", cell: "0x1E2C8AFF", now: "0x2E45C8FF", bar: "0x080F3EFF", yellow: "0xFFEB3BFF", white: "0xFFFFFFFF", pale: "0xB8C6FFFF", red: "0xB71C1CFF", orange: "0xFF9800FF", blue: "0x4FC3F7FF" }
    m.wx.removeChildrenIndex(m.wx.getChildCount(), 0)
    m.wx.appendChild(mkRect(0, 0, 1280, 720, "0x000000FF"))
    body = CreateObject("roSGNode", "Group")
    body.translation = [160, 234]
    m.wxA = CreateObject("roSGNode", "Group")
    m.wxA.id = "wxA"
    m.wxB = CreateObject("roSGNode", "Group")
    m.wxB.id = "wxB"
    m.wxB.translation = [960, 0]
    body.appendChild(m.wxA)
    body.appendChild(m.wxB)
    m.wx.appendChild(body)
    m.wx.appendChild(mkRect(0, 0, 160, 720, "0x000000FF"))
    m.wx.appendChild(mkRect(1120, 0, 160, 720, "0x000000FF"))
    m.wxHead = CreateObject("roSGNode", "Group")
    m.wxHead.translation = [160, 0]
    m.wx.appendChild(m.wxHead)
    ' one-second slide between screens (smoothstep ~ inOutCubic), 9 s hold
    an = CreateObject("roSGNode", "Animation")
    an.duration = 1
    an.easeFunction = "inOutCubic"
    i1 = CreateObject("roSGNode", "Vector2DFieldInterpolator")
    i1.fieldToInterp = "wxA.translation"
    i1.key = [0.0, 1.0]
    i1.keyValue = [[0.0, 0.0], [-960.0, 0.0]]
    i2 = CreateObject("roSGNode", "Vector2DFieldInterpolator")
    i2.fieldToInterp = "wxB.translation"
    i2.key = [0.0, 1.0]
    i2.keyValue = [[960.0, 0.0], [0.0, 0.0]]
    an.appendChild(i1)
    an.appendChild(i2)
    m.wx.appendChild(an)
    an.observeField("state", "onWxSlide")
    m.wxAnim = an
    hold = CreateObject("roSGNode", "Timer")
    hold.duration = 9
    hold.repeat = false
    hold.observeField("fire", "onWxHold")
    m.wxHold = hold
    m.wxSliding = false
    m.wxPageIdx = 0
    m.wxFetched = 0
    m.wxClk = invalid
end sub

function wxT(g as object, x as float, y as float, w as float, text as string, fs as string, color as string, align as string) as object
    l = CreateObject("roSGNode", "Label")
    l.translation = [Int(x * 1.5), Int(y * 1.5)]
    if w > 0 then l.width = Int(w * 1.5)
    l.font = m.wxF[fs]
    l.text = text
    l.color = color
    l.horizAlign = align
    g.appendChild(l)
    return l
end function

function wxTC(g as object, cx as float, y as float, w as float, text as string, fs as string, color as string) as object
    return wxT(g, cx - w / 2, y, w, text, fs, color, "center")
end function

sub wxR(g as object, x0 as float, y0 as float, x1 as float, y1 as float, color as string)
    g.appendChild(mkRect(Int(x0 * 1.5), Int(y0 * 1.5), Int((x1 - x0) * 1.5), Int((y1 - y0) * 1.5), color))
end sub

sub wxPoster(g as object, uri as string, x as float, y as float, w as float, h as float)
    p = CreateObject("roSGNode", "Poster")
    p.uri = uri
    p.translation = [Int(x * 1.5), Int(y * 1.5)]
    p.width = Int(w * 1.5)
    p.height = Int(h * 1.5)
    p.loadDisplayMode = "scaleToFit"
    g.appendChild(p)
end sub

sub wxIcon(g as object, code as integer, cx as float, cy as float, s as float, day as boolean)
    wxPoster(g, "pkg:/images/wx/i_" + wxIconKey(code, day) + ".png", cx - s, cy - s, 2 * s, 2 * s)
end sub

' width of a text in 640-space (measured with the real font)
function wxW(text as string, fs as string) as float
    l = CreateObject("roSGNode", "Label")
    l.font = m.wxF[fs]
    l.text = text
    w = l.boundingRect().width
    if w <= 0 then w = Len(text) * m.wxF[fs].size * 0.62
    return w / 1.5
end function

' ---------- pages ----------

function wxPages() as object
    d = m.wxData
    if d = invalid then return ["none"]
    p = []
    if d.alerts.count() > 0 then p.push("alerts")
    p.push("current")
    p.push("hourly")
    p.push("today")
    p.push("extended")
    return p
end function

function wxTab(p as string) as string
    if p = "alerts" then return "ALERTS"
    if p = "current" then return "NOW"
    if p = "hourly" then return "HOURLY"
    if p = "today" then return "TODAY"
    if p = "extended" then return "EXTENDED"
    return "WEATHER"
end function

function wxTitle(p as string) as string
    if p = "alerts" then return "WEATHER ALERTS"
    if p = "current" then return "CURRENT CONDITIONS"
    if p = "hourly" then return "HOURLY FORECAST"
    if p = "today" then return "TODAY'S FORECAST"
    if p = "extended" then return "EXTENDED FORECAST"
    return "LOCAL WEATHER"
end function

sub wxDrawAll()
    wxDrawHeader()
    pages = wxPages()
    wxDrawBody(m.wxA, pages[m.wxPageIdx mod pages.count()])
    m.wxB.removeChildrenIndex(m.wxB.getChildCount(), 0)
end sub

sub wxDrawHeader()
    g = m.wxHead
    g.removeChildrenIndex(g.getChildCount(), 0)
    c = m.wc
    d = m.wxData
    pages = wxPages()
    page = pages[m.wxPageIdx mod pages.count()]
    now = clockNow(0).epoch
    wxPoster(g, "pkg:/images/wx/hdr.png", 0, 0, 640, 126)
    wxPoster(g, "pkg:/images/wx/wordmark.png", 8, 4, 208, 78)
    wxT(g, 14, 98, 90, "WEATHER", "s", c.yellow, "left")
    m.wxClk = wxT(g, 0, 88, 190, "", "b", c.white, "right")
    m.wxAmpm = wxT(g, 194, 97, 30, "", "s", c.yellow, "left")
    wxClockTick()
    ' title box: yellow edge, the Cumulus logo, place / screen / updated
    wxR(g, 226, 6, 634, 120, c.yellow)
    wxR(g, 228, 8, 632, 118, c.cell)
    wxR(g, 234, 14, 334, 90, c.dark)
    wxPoster(g, "pkg:/images/logos/51.png", 234, 16, 100, 72)
    place = ""
    if d <> invalid then place = UCase(d.place)
    wxT(g, 342, 12, 282, place, "b", c.white, "left")
    wxT(g, 342, 44, 282, wxTitle(page), "b", c.yellow, "left")
    if d <> invalid and m.wxFetched > 0 then
        age = now - m.wxFetched
        f = wxLocal(m.wxFetched)
        when = wxHm(f) + " " + wxAp(f)
        if age > 72000 then when = wxMonth(f) + " " + f.GetDayOfMonth().toStr() + " " + when
        if age > 3600 then
            wxT(g, 342, 88, 282, "LAST UPDATED " + when, "s", c.orange, "left")
        else
            wxT(g, 342, 88, 282, "UPDATED " + when, "s", c.pale, "left")
        end if
    end if
    ' tab strip: the date, then one tab per screen (the shown one highlighted)
    wxR(g, 0, 126, 640, 156, c.bar)
    wxR(g, 0, 126, 640, 128, c.yellow)
    ld = wxLocal(now)
    wxT(g, 10, 134, 110, wxDay(ld) + " " + wxMonth(ld) + " " + ld.GetDayOfMonth().toStr(), "s", c.yellow, "left")
    xr = 632.0
    for i = pages.count() - 1 to 0 step -1
        p = pages[i]
        tw = wxW(wxTab(p), "s") + 12
        x0 = xr - tw
        col = c.pale
        if p = page then
            col = c.yellow
            bg = c.now
            if p = "alerts" then bg = c.red
            wxR(g, x0, 131, xr, 153, bg)
        end if
        wxT(g, x0 + 6, 134, 0, wxTab(p), "s", col, "left")
        xr = x0 - 4
    end for
end sub

' the ticking clock: "10:29:45" big white right-aligned at x 216, "PM" small yellow after it
sub wxClockTick()
    if m.wxOn <> true or m.wxClk = invalid then return
    d = wxLocal(clockNow(0).epoch)
    s = d.GetSeconds()
    ss = s.toStr()
    if s < 10 then ss = "0" + ss
    m.wxClk.text = wxHm(d) + ":" + ss
    m.wxAmpm.text = wxAp(d)
end sub

sub wxDrawBody(g as object, page as string)
    g.removeChildrenIndex(g.getChildCount(), 0)
    wxR(g, 0, 0, 640, 324, m.wc.line)
    d = m.wxData
    if page = "none" or d = invalid then
        wxPageNone(g)
    else if page = "alerts" then
        wxPageAlerts(g, d)
    else if page = "current" then
        wxPageCurrent(g, d)
    else if page = "hourly" then
        wxPageHourly(g, d)
    else if page = "today" then
        wxPageToday(g, d)
    else
        wxPageExtended(g, d)
    end if
end sub

sub wxPageNone(g as object)
    c = m.wc
    wxR(g, 10, 10, 630, 314, c.cell)
    if wxZip() = "" then
        wxTC(g, 320, 110, 600, "SET YOUR ZIP CODE", "b", c.yellow)
        wxTC(g, 320, 160, 600, "Press OK, then Weather ZIP,", "s", c.white)
        wxTC(g, 320, 185, 600, "or use the phone remote.", "s", c.white)
    else if m.wxErr <> "" then
        wxTC(g, 320, 120, 600, "WEATHER DATA NOT AVAILABLE", "b", c.yellow)
        wxTC(g, 320, 160, 600, m.wxErr, "s", c.white)
    else
        wxTC(g, 320, 130, 600, "LOADING WEATHER...", "b", c.yellow)
    end if
end sub

sub wxNotAvailable(g as object, text as string)
    wxR(g, 10, 10, 630, 314, m.wc.cell)
    wxTC(g, 320, 150, 600, text, "b", m.wc.pale)
end sub

' label left, value right, in the right-hand panel; separators between rows
sub wxRows(g as object, y0 as float, stp as float, labels as object, values as object)
    c = m.wc
    for i = 0 to labels.count() - 1
        y = y0 + i * stp
        wxT(g, 322, y + 8, 150, labels[i], "s", c.pale, "left")
        wxT(g, 470, y + 2, 148, values[i], "b", c.white, "right")
        if i < labels.count() - 1 then wxR(g, 322, y + stp - 8, 618, y + stp - 7, c.line)
    end for
end sub

sub wxPageCurrent(g as object, d as object)
    c = m.wc
    wxR(g, 10, 10, 300, 314, c.cell)
    wxIcon(g, d.code, 155, 86, 64, d.isDay)
    wxTC(g, 155, 150, 280, wxDeg(d.temp), "h", c.white)
    wxTC(g, 155, 214, 270, wxCondition(d.code, d.isDay), "b", c.yellow)
    wxTC(g, 155, 256, 270, "FEELS LIKE " + wxDeg(d.feels), "s", c.pale)
    wxR(g, 310, 10, 630, 314, c.cell)
    vis = ""
    if d.visibility < 10 then
        v10 = Int(d.visibility * 10 + 0.5)
        vis = (v10 \ 10).toStr() + "." + (v10 mod 10).toStr()
    else
        vis = wxRnd(d.visibility).toStr()
    end if
    p100 = Int(d.pressure * 100 + 0.5)
    pr = (p100 \ 100).toStr() + "." + Right("0" + (p100 mod 100).toStr(), 2)
    wind = "Calm"
    if wxRnd(d.windSpeed) <> 0 then wind = wxCompass(d.windDir) + " " + wxRnd(d.windSpeed).toStr() + " MPH"
    labels = ["HUMIDITY", "DEW POINT", "WIND"]
    values = [d.humidity.toStr() + "%", wxDeg(d.dew), wind]
    if d.gusts <> invalid then
        if wxRnd(d.gusts) > wxRnd(d.windSpeed) + 4 then
            labels.push("GUSTS")
            values.push(wxRnd(d.gusts).toStr() + " MPH")
        end if
    end if
    labels.push("PRESSURE") : values.push(pr + " in")
    labels.push("VISIBILITY") : values.push(vis + " mi")
    wxRows(g, 18, 48, labels, values)
end sub

sub wxPageHourly(g as object, d as object)
    c = m.wc
    cn = clockNow(0)
    cur = wxLocal(cn.epoch)
    fromT = cn.epoch - cur.GetMinutes() * 60 - cur.GetSeconds()
    hours = []
    for each h in d.hours
        if h.t >= fromT and hours.count() < 8 then hours.push(h)
    end for
    wxR(g, 10, 6, 630, 30, c.cell)
    wxT(g, 22, 11, 100, "TIME", "s", c.yellow, "left")
    wxT(g, 150, 11, 80, "TEMP", "s", c.yellow, "left")
    wxT(g, 236, 11, 200, "CONDITIONS", "s", c.yellow, "left")
    wxT(g, 552, 11, 70, "RAIN", "s", c.yellow, "left")
    if hours.count() = 0 then
        wxR(g, 10, 34, 630, 314, c.cell)
        wxTC(g, 320, 150, 600, "Hourly forecast not available", "b", c.pale)
        return
    end if
    for i = 0 to hours.count() - 1
        h = hours[i]
        y = 34 + i * 35
        wxR(g, 10, y, 630, y + 33, c.cell)
        ld = wxLocal(h.t)
        hr = ld.GetHours()
        day = hr >= 6 and hr < 19
        col = c.white
        if i = 0 then col = c.yellow
        wxT(g, 22, y + 4, 125, wxHm(ld).split(":")[0] + " " + wxAp(ld), "b", col, "left")
        wxT(g, 150, y + 4, 60, wxDeg(h.temp), "b", c.white, "left")
        wxIcon(g, h.code, 214, y + 16, 22, day)
        wxT(g, 236, y + 4, 300, wxCondition(h.code, day), "b", c.white, "left")
        if h.rain <> invalid then
            rc = c.pale
            if h.rain >= 50 then rc = c.blue
            wxT(g, 552, y + 4, 76, h.rain.toStr() + "%", "b", rc, "left")
        end if
    end for
end sub

function wxToday(d as object) as object
    cn = clockNow(0)
    start = cn.epoch - cn.sod
    for each x in d.days
        if x.t >= start and x.t < start + 86400 then return x
    end for
    if d.days.count() > 0 then return d.days[0]
    return invalid
end function

sub wxPageToday(g as object, w as object)
    c = m.wc
    d = wxToday(w)
    if d = invalid then
        wxNotAvailable(g, "Today's forecast not available")
        return
    end if
    wxR(g, 10, 10, 300, 314, c.cell)
    wxIcon(g, d.code, 155, 86, 64, true)
    wxTC(g, 155, 150, 270, wxText(d.code), "b", c.yellow)
    ' "HIGH 85°" / "LOW 61°": small label + big temperature, centred together on the left panel
    hw = wxW("HIGH ", "s")
    tw = wxW(wxDeg(d.hi), "h")
    x = 155 - (hw + tw) / 2
    wxT(g, x, 216, 0, "HIGH ", "s", c.pale, "left")
    wxT(g, x + hw, 186, 0, wxDeg(d.hi), "h", c.white, "left")
    lw = wxW("LOW ", "s")
    tw = wxW(wxDeg(d.lo), "b")
    x = 155 - (lw + tw) / 2
    wxT(g, x, 263, 0, "LOW ", "s", c.pale, "left")
    wxT(g, x + lw, 254, 0, wxDeg(d.lo), "b", c.pale, "left")
    wxR(g, 310, 10, 630, 314, c.cell)
    rain = "--"
    if d.rain <> invalid then rain = d.rain.toStr() + "%"
    uv = "--"
    if d.uv <> invalid then uv = wxRnd(d.uv).toStr()
    wm = "--"
    if d.wind <> invalid then wm = wxRnd(d.wind).toStr() + " MPH"
    wxRows(g, 22, 56, ["CHANCE OF RAIN", "SUNRISE", "SUNSET", "UV INDEX", "WIND UP TO"], [rain, wxTime(d.sunrise), wxTime(d.sunset), uv, wm])
end sub

sub wxPageExtended(g as object, w as object)
    c = m.wc
    cn = clockNow(0)
    noon = cn.epoch - cn.sod + 43200
    days = []
    for each x in w.days
        if x.t > noon and days.count() < 6 then days.push(x)
    end for
    if days.count() = 0 then
        wxNotAvailable(g, "Extended forecast not available")
        return
    end if
    cw = Int(620 / days.count())
    for i = 0 to days.count() - 1
        d = days[i]
        x0 = 10 + i * cw
        x1 = x0 + cw - 4
        cx = (x0 + x1) / 2
        pw = x1 - x0 - 8
        ld = wxLocal(d.t + 7200)
        wxR(g, x0, 10, x1, 314, c.cell)
        wxTC(g, cx, 16, pw, wxDay(ld), "b", c.yellow)
        wxTC(g, cx, 46, pw, wxMonth(ld) + " " + ld.GetDayOfMonth().toStr(), "s", c.pale)
        wxIcon(g, d.code, cx, 100, 34, true)
        t = wxTC(g, cx, 146, pw, wxText(d.code), "s", c.white)
        t.wrap = true
        t.maxLines = 2
        t.height = Int(2 * 17 * 1.5)
        wxT(g, cx - 20, 190, 40, "HI", "s", c.pale, "left")
        wxT(g, cx - 20, 204, pw, wxDeg(d.hi), "b", c.white, "left")
        wxT(g, cx - 20, 236, 40, "LO", "s", c.pale, "left")
        wxT(g, cx - 20, 250, pw, wxDeg(d.lo), "b", c.pale, "left")
        if d.rain <> invalid then
            rc = c.pale
            if d.rain >= 50 then rc = c.blue
            wxTC(g, cx, 290, pw, "RAIN " + d.rain.toStr() + "%", "s", rc)
        end if
    end for
end sub

sub wxPageAlerts(g as object, d as object)
    c = m.wc
    wxR(g, 10, 10, 630, 314, c.cell)
    n = d.alerts.count()
    show = n
    if show > 3 then show = 3
    y = 18.0
    for i = 0 to show - 1
        a = d.alerts[i]
        wxR(g, 18, y, 622, y + 30, c.red)
        t = wxT(g, 24, y + 2, 590, UCase(a.event), "b", c.white, "left")
        t2 = wxT(g, 24, y + 34, 592, a.headline, "s", c.white, "left")
        t2.wrap = true
        t2.maxLines = 3
        t2.height = Int(3 * 17 * 1.5)
        y = y + 90
    end for
    if n > show then
        more = n - show
        txt = "+ " + more.toStr() + " MORE ALERT"
        if more > 1 then txt = txt + "S"
        wxT(g, 24, 292, 400, txt, "s", c.yellow, "left")
    end if
end sub

' ---------- running the channel ----------

sub wxStart()
    wxInit()
    m.wxOn = true
    m.curStop = 0
    ttl = "Cumulus weather"
    if wxZip() <> "" then ttl = ttl + "  -  ZIP " + wxZip()
    m.cur = { id: "", title: ttl, nextTitle: "", nextStart: 0, asp: 133 }
    m.standby.visible = false
    m.wx.visible = true
    if m.wxData = invalid or m.wxData.zip <> wxZip() then
        m.wxData = invalid
        wxFetch()
    end if
    m.wxPageIdx = 0
    m.wxSliding = false
    wxDrawAll()
    m.wxHold.control = "stop"
    m.wxHold.control = "start"
    if wxZip() = "" and m.zipAsked <> true then
        m.zipAsked = true
        askZip()
    end if
    ' music through the video player (audio only)
    c = CreateObject("roSGNode", "ContentNode")
    c.url = "https://archive.org/download/smooth-jazz-fm-1991/Smooth%20Jazz%20FM%201991.mp3"
    c.streamFormat = "mp3"
    m.video.content = c
    m.video.control = "play"
end sub

sub wxStop()
    if m.wxOn = true then
        m.wxOn = false
        m.wxHold.control = "stop"
        m.wxAnim.control = "stop"
        m.wxSliding = false
        m.wx.visible = false
        m.video.control = "stop"
    end if
end sub

sub wxFetch()
    m.wxAge = 0
    if wxZip() = "" then return
    t = CreateObject("roSGNode", "WeatherTask")
    t.zip = wxZip()
    t.observeField("result", "onWxData")
    m.wxTask = t
    t.control = "RUN"
end sub

sub onWxData()
    r = m.wxTask.result
    if r.ok = true then
        m.wxData = r
        m.wxErr = ""
        m.wxFetched = clockNow(0).epoch
    else
        m.wxErr = r.error
    end if
    if m.wxOn = true and not m.wxSliding then wxDrawAll()
end sub

' called from onTick (every 5 s): reload every 15 min (1 min after a failure; old data stays up)
sub wxTick()
    if m.wxOn <> true then return
    m.wxAge = m.wxAge + 1
    lim = 180
    if m.wxErr <> "" then lim = 12
    if m.wxAge >= lim then wxFetch()
end sub

sub onWxHold()
    if m.wxOn <> true then return
    pages = wxPages()
    if pages.count() < 2 then
        m.wxHold.control = "start"
        return
    end if
    m.wxSliding = true
    wxDrawBody(m.wxB, pages[(m.wxPageIdx + 1) mod pages.count()])
    m.wxAnim.control = "start"
end sub

sub onWxSlide()
    if m.wxAnim.state <> "stopped" or m.wxSliding <> true then return
    m.wxSliding = false
    m.wxPageIdx = m.wxPageIdx + 1
    m.wxA.translation = [0, 0]
    m.wxB.translation = [960, 0]
    if m.wxOn <> true then return
    wxDrawAll()
    m.wxHold.control = "stop"
    m.wxHold.control = "start"
end sub

' ---------- ZIP entry (menu row, or the phone remote) ----------

sub askZip()
    d = CreateObject("roSGNode", "StandardKeyboardDialog")
    d.title = "Weather ZIP code"
    d.message = ["Type your 5-digit ZIP,", "then choose Save."]
    d.text = wxZip()
    d.buttons = ["Save", "Cancel"]
    d.observeFieldScoped("buttonSelected", "onZipButton")
    m.kbd = d
    m.top.dialog = d
end sub

sub onZipButton()
    d = m.kbd
    pick = d.buttonSelected
    z = d.text.trim()
    d.close = true
    m.kbd = invalid
    m.top.setFocus(true)
    if pick = 0 and Len(z) = 5 and z.toInt() > 0 then setZip(z)
end sub

' saves the ZIP (from the menu keyboard or the phone remote) and reloads the weather
sub setZip(z as string)
    m.reg.Write("zip", z)
    m.reg.Flush()
    m.wxData = invalid
    m.wxErr = ""
    if m.menuOpen and m.mScreen = "root" then refreshScreen()
    if m.wxOn = true then
        wxFetch()
        if not m.wxSliding then wxDrawAll()
    end if
end sub

' ---------- phone remote (see RemoteServer.brs): commands in, state out ----------

sub remoteStart()
    t = CreateObject("roSGNode", "RemoteServer")
    t.observeField("cmd", "onRemoteCmd")
    m.remote = t
    t.control = "RUN"
end sub

function remoteIp() as string
    a = CreateObject("roDeviceInfo").GetIPAddrs()
    for each k in a
        return a[k]
    end for
    return ""
end function

sub remotePush()
    if m.remote = invalid or m.channels.count() = 0 then return
    s = { mode: "watch", title: "", zip: wxZip(), favorite: false, standBy: m.standby.visible, onDemand: false }
    if m.menuOpen then s.mode = "menu"
    if m.guideOpen then s.mode = "guide"
    ch = m.channels[m.idx]
    s.channel = { number: ch.ch, name: ch.name }
    s.favorite = isFav(ch.ch)
    if m.cur <> invalid then s.title = m.cur.title
    if m.curStop > 0 then
        left = m.curStop - clockNow(0).epoch
        if left > 0 then s.minutesLeft = Int(left / 60) + 1
    else if m.wxOn <> true then
        s.onDemand = true
    end if
    if m.sleepMin > 0 then s.sleep = m.sleepMin
    m.remote.info = FormatJson(s)
end sub

sub onRemoteCmd()
    c = m.remote.cmd
    i = Instr(1, c, "|")
    kind = Left(c, i - 1)
    arg = Mid(c, i + 1)
    if m.top.dialog <> invalid then return
    if m.sleepWarned then
        m.sleepAt = 0
        m.sleepMin = 0
        m.sleepWarned = false
    end if
    if kind = "key" then
        remoteKey(arg)
    else if kind = "channel" then
        n = arg.toInt()
        for j = 0 to m.channels.count() - 1
            if m.channels[j].ch = n then
                if m.menuOpen then closeMenu()
                if m.guideOpen then closeGuide()
                tuneIdx(j)
            end if
        end for
    else if kind = "zip" then
        if Len(arg) = 5 and arg.toInt() > 0 then setZip(arg)
    else if kind = "search" then
        q = arg.trim()
        if q <> "" then
            if m.guideOpen then closeGuide()
            if not m.menuOpen then openMenu()
            m.query = q
            pushScreen("odsearch", 0)
        end if
    else if kind = "power" then
        m.video.control = "stop"
        m.top.quit = true
    end if
    remotePush()
end sub

sub remoteKey(k as string)
    keys = { up: "up", down: "down", left: "left", right: "right", ok: "OK", back: "back" }
    if keys[k] <> invalid then
        onKeyEvent(keys[k], true)
    else if k = "guide" then
        if m.menuOpen then closeMenu()
        if not m.guideOpen then openGuide()
    else if k = "menu" then
        if m.guideOpen then closeGuide()
        if not m.menuOpen then openMenu()
    else if k = "info" then
        showBanner()
    else if k = "ondemand" then
        if m.guideOpen then closeGuide()
        openMenu()
        pushScreen("odch", 0)
    else if k = "favorite" then
        c = m.channels[m.idx].ch.toStr()
        if m.fav[c] = true then m.fav.delete(c) else m.fav[c] = true
        saveSet("fav", m.fav)
        if m.menuOpen and m.mScreen = "root" then refreshScreen()
    else if k = "sleep" then
        cycleSleep()
        if m.menuOpen and m.mScreen = "root" then refreshScreen()
    else if m.menuOpen or m.guideOpen then
        return
    else if k = "channelUp" then
        tuneIdx(nextIdx(1))
    else if k = "channelDown" then
        tuneIdx(nextIdx(-1))
    else if k = "last" then
        if m.prevIdx >= 0 then tuneIdx(m.prevIdx)
    end if
end sub

' ---------- the "Phone remote" menu screen: QR code (if this build has one for this Roku's address) + address ----------

sub drawQr()
    ip = remoteIp()
    url = "http://" + ip + ":8765"
    m.menu.appendChild(mkRect(300, 100, 680, 520, "0x0A0A3AF0"))
    m.menu.appendChild(mkLabel(330, 112, 620, 50, "PHONE REMOTE", "0xFFD400FF"))
    q = invalid
    if ip <> "" then q = qrMatrix(url)
    if q <> invalid then
        sc = 297 \ (q.n + 8)
        m.menu.appendChild(mkRect(330, 180, 303, 303, "0xFFFFFFFF"))
        ox = 330 + (303 - q.n * sc) \ 2
        oy = 180 + (303 - q.n * sc) \ 2
        for r = 0 to q.n - 1
            c = 0
            while c < q.n
                if q.m[r * q.n + c] = 1 then
                    e = c
                    while e + 1 < q.n and q.m[r * q.n + e + 1] = 1
                        e = e + 1
                    end while
                    m.menu.appendChild(mkRect(ox + c * sc, oy + r * sc, (e - c + 1) * sc, sc, "0x000000FF"))
                    c = e + 1
                else
                    c = c + 1
                end if
            end while
        end for
        m.menu.appendChild(mkLabel(660, 190, 300, 40, "Scan with your", "0xFFFFFFFF"))
        m.menu.appendChild(mkLabel(660, 232, 300, 40, "phone camera.", "0xFFFFFFFF"))
        m.menu.appendChild(mkLabel(660, 330, 300, 40, url, "0xFFD400FF"))
        m.menu.appendChild(mkLabel(660, 380, 300, 36, "Home Wi-Fi only.", "0xB0B0D0FF"))
        m.menu.appendChild(mkLabel(660, 410, 300, 36, "Works while this", "0xB0B0D0FF"))
        m.menu.appendChild(mkLabel(660, 440, 300, 36, "app is open.", "0xB0B0D0FF"))
    else
        m.menu.appendChild(mkLabel(330, 190, 620, 40, "On your phone (same Wi-Fi as this Roku),", "0xFFFFFFFF"))
        m.menu.appendChild(mkLabel(330, 232, 620, 40, "open this address in a web browser:", "0xFFFFFFFF"))
        m.menu.appendChild(mkLabel(330, 310, 620, 50, url, "0xFFD400FF"))
        m.menu.appendChild(mkLabel(330, 400, 620, 36, "Home Wi-Fi only, no password. Works", "0xB0B0D0FF"))
        m.menu.appendChild(mkLabel(330, 432, 620, 36, "while this app is open.", "0xB0B0D0FF"))
    end if
    m.menu.appendChild(mkLabel(330, 574, 620, 36, "BACK return", "0xB0B0D0FF"))
end sub

' ---------- About / disclaimer ----------

sub drawAbout()
    wxInit()
    m.menu.appendChild(mkRect(300, 100, 680, 520, "0x0A0A3AF0"))
    m.menu.appendChild(mkLabel(330, 112, 620, 50, "ABOUT ARCHIVE TV", "0xFFD400FF"))
    txt = "Archive TV is an unofficial, independent, free project. All video and audio comes from the Internet Archive (archive.org) and its uploaders; Archive TV only lists and plays it. It is not affiliated with or endorsed by the Internet Archive, and we are not responsible for the content. Some channels can include mature content: use Parental lock in the menu."
    txt = txt + chr(10) + chr(10) + "Weather: Open-Meteo, the National Weather Service and zippopotam.us. Font: Liberation Sans (SIL Open Font License 1.1)."
    txt = txt + chr(10) + chr(10) + "Free software (GPL-3.0): github.com/dontaco2000/archive-tv-roku"
    l = CreateObject("roSGNode", "Label")
    l.translation = [330, 170]
    l.width = 620
    l.height = 390
    l.wrap = true
    l.font = m.wxF.s
    l.color = "0xFFFFFFFF"
    l.text = txt
    m.menu.appendChild(l)
    m.menu.appendChild(mkLabel(330, 574, 620, 36, "BACK return", "0xB0B0D0FF"))
end sub
' ---------- QR code encoder (byte mode, error level M, versions 1-3 = up to 42 characters) ----------
' qrMatrix(text) -> { n: size, m: flat array of 0/1 (row * n + column) }, or invalid when the text is too long.
' Written for the phone-remote screen so the QR code is made on the Roku from its own address.

function qrXor(a as integer, b as integer) as integer
    return (a or b) - (a and b)
end function

sub qrPut(bits as object, v as integer, cnt as integer)
    for i = cnt - 1 to 0 step -1
        bits.Push((v >> i) and 1)
    end for
end sub

function qrMatrix(text as string) as object
    ba = CreateObject("roByteArray")
    ba.FromAsciiString(text)
    n = ba.Count()
    dataCw = [16, 28, 44]
    ecCw = [10, 16, 26]
    caps = [14, 26, 42]
    ver = 0
    for i = 0 to 2
        if ver = 0 and n <= caps[i] then ver = i + 1
    end for
    if ver = 0 then return invalid
    nd = dataCw[ver - 1]
    ne = ecCw[ver - 1]

    ' data bits
    bits = []
    qrPut(bits, 4, 4)
    qrPut(bits, n, 8)
    for i = 0 to n - 1
        qrPut(bits, ba[i], 8)
    end for
    total = nd * 8
    t = 0
    while bits.Count() < total and t < 4
        bits.Push(0)
        t = t + 1
    end while
    while bits.Count() mod 8 <> 0
        bits.Push(0)
    end while
    cw = []
    for i = 0 to bits.Count() \ 8 - 1
        v = 0
        for j = 0 to 7
            v = (v << 1) or bits[i * 8 + j]
        end for
        cw.Push(v)
    end for
    pad = 236
    while cw.Count() < nd
        cw.Push(pad)
        if pad = 236 then pad = 17 else pad = 236
    end while

    ' Reed-Solomon over GF(256)
    ex = []
    lg = []
    for i = 0 to 255
        lg.Push(0)
    end for
    x = 1
    for i = 0 to 254
        ex.Push(x)
        lg[x] = i
        x = x << 1
        if x >= 256 then x = qrXor(x, 285)
    end for
    for i = 255 to 509
        ex.Push(ex[i - 255])
    end for
    g = [1]
    for i = 0 to ne - 1
        ng = []
        for j = 0 to g.Count()
            ng.Push(0)
        end for
        for j = 0 to g.Count() - 1
            ng[j] = qrXor(ng[j], g[j])
            if g[j] <> 0 then ng[j + 1] = qrXor(ng[j + 1], ex[lg[g[j]] + i])
        end for
        g = ng
    end for
    msg = []
    for i = 0 to nd - 1
        msg.Push(cw[i])
    end for
    for i = 1 to ne
        msg.Push(0)
    end for
    for i = 0 to nd - 1
        c = msg[i]
        if c <> 0 then
            for j = 0 to ne
                if g[j] <> 0 then msg[i + j] = qrXor(msg[i + j], ex[lg[g[j]] + lg[c]])
            end for
        end if
    end for
    all = []
    for i = 0 to nd - 1
        all.Push(cw[i])
    end for
    for i = nd to nd + ne - 1
        all.Push(msg[i])
    end for
    allBits = []
    for i = 0 to all.Count() - 1
        qrPut(allBits, all[i], 8)
    end for

    ' function patterns
    s = 17 + 4 * ver
    mx = []
    fn = []
    for i = 1 to s * s
        mx.Push(0)
        fn.Push(0)
    end for
    for k = 0 to 2
        r0 = 0
        c0 = 0
        if k = 1 then c0 = s - 7
        if k = 2 then r0 = s - 7
        for dr = -1 to 7
            for dc = -1 to 7
                r = r0 + dr
                c = c0 + dc
                if r >= 0 and r < s and c >= 0 and c < s then
                    v = 0
                    if dr >= 0 and dr <= 6 and dc >= 0 and dc <= 6 then
                        if dr = 0 or dr = 6 or dc = 0 or dc = 6 or (dr >= 2 and dr <= 4 and dc >= 2 and dc <= 4) then v = 1
                    end if
                    mx[r * s + c] = v
                    fn[r * s + c] = 1
                end if
            end for
        end for
    end for
    for i = 8 to s - 9
        v = 1 - (i mod 2)
        mx[6 * s + i] = v
        fn[6 * s + i] = 1
        mx[i * s + 6] = v
        fn[i * s + 6] = 1
    end for
    if ver >= 2 then
        for dr = -2 to 2
            for dc = -2 to 2
                v = 0
                if Abs(dr) = 2 or Abs(dc) = 2 or (dr = 0 and dc = 0) then v = 1
                mx[(s - 7 + dr) * s + s - 7 + dc] = v
                fn[(s - 7 + dr) * s + s - 7 + dc] = 1
            end for
        end for
    end if
    for i = 0 to 8
        fn[8 * s + i] = 1
        fn[i * s + 8] = 1
    end for
    for i = 0 to 7
        fn[8 * s + s - 1 - i] = 1
        fn[(s - 1 - i) * s + 8] = 1
    end for
    mx[(s - 8) * s + 8] = 1
    fn[(s - 8) * s + 8] = 1

    ' data placement (zigzag from the bottom right)
    idx = 0
    up = true
    c = s - 1
    while c > 0
        if c = 6 then c = 5
        for k = 0 to s - 1
            r = k
            if up then r = s - 1 - k
            for dc = 0 to 1
                cc = c - dc
                if fn[r * s + cc] = 0 then
                    if idx < allBits.Count() then mx[r * s + cc] = allBits[idx]
                    idx = idx + 1
                end if
            end for
        end for
        up = not up
        c = c - 2
    end while

    ' pick the mask with the lowest penalty
    best = invalid
    bestP = 999999
    for mk = 0 to 7
        t = []
        for i = 0 to s * s - 1
            v = mx[i]
            if fn[i] = 0 then
                r = i \ s
                cc = i mod s
                hit = false
                if mk = 0 then hit = ((r + cc) mod 2 = 0)
                if mk = 1 then hit = (r mod 2 = 0)
                if mk = 2 then hit = (cc mod 3 = 0)
                if mk = 3 then hit = ((r + cc) mod 3 = 0)
                if mk = 4 then hit = (((r \ 2) + (cc \ 3)) mod 2 = 0)
                if mk = 5 then hit = (((r * cc) mod 2) + ((r * cc) mod 3) = 0)
                if mk = 6 then hit = ((((r * cc) mod 2) + ((r * cc) mod 3)) mod 2 = 0)
                if mk = 7 then hit = ((((r + cc) mod 2) + ((r * cc) mod 3)) mod 2 = 0)
                if hit then v = 1 - v
            end if
            t.Push(v)
        end for
        qrFormat(t, s, mk)
        p = qrPenalty(t, s)
        if p < bestP then
            bestP = p
            best = t
        end if
    end for
    return { n: s, m: best }
end function

sub qrFormat(t as object, s as integer, mk as integer)
    d = mk << 10
    for i = 14 to 10 step -1
        if (d and (1 << i)) <> 0 then d = qrXor(d, 1335 << (i - 10))
    end for
    f = qrXor((mk << 10) or d, 21522)
    for i = 0 to 14
        b = (f >> i) and 1
        ' first copy
        if i <= 5 then
            t[i * s + 8] = b
        else if i = 6 then
            t[7 * s + 8] = b
        else if i = 7 then
            t[8 * s + 8] = b
        else if i = 8 then
            t[8 * s + 7] = b
        else
            t[8 * s + 14 - i] = b
        end if
        ' second copy
        if i < 8 then
            t[8 * s + s - 1 - i] = b
        else
            t[(s - 15 + i) * s + 8] = b
        end if
    end for
end sub

function qrPenalty(t as object, s as integer) as integer
    p = 0
    dark = 0
    for i = 0 to s * s - 1
        dark = dark + t[i]
    end for
    for pass = 0 to 1
        for a = 0 to s - 1
            rl = 1
            line = []
            for b = 0 to s - 1
                if pass = 0 then
                    line.Push(t[a * s + b])
                else
                    line.Push(t[b * s + a])
                end if
            end for
            for b = 1 to s - 1
                if line[b] = line[b - 1] then
                    rl = rl + 1
                    if rl = 5 then
                        p = p + 3
                    else if rl > 5 then
                        p = p + 1
                    end if
                else
                    rl = 1
                end if
            end for
            for b = 0 to s - 11
                if line[b] = 1 and line[b + 1] = 0 and line[b + 2] = 1 and line[b + 3] = 1 and line[b + 4] = 1 and line[b + 5] = 0 and line[b + 6] = 1 then
                    if line[b + 7] = 0 and line[b + 8] = 0 and line[b + 9] = 0 and line[b + 10] = 0 then p = p + 40
                    if b >= 4 then
                        if line[b - 1] = 0 and line[b - 2] = 0 and line[b - 3] = 0 and line[b - 4] = 0 then p = p + 40
                    end if
                end if
            end for
        end for
    end for
    for r = 0 to s - 2
        for c = 0 to s - 2
            v = t[r * s + c]
            if v = t[r * s + c + 1] and v = t[(r + 1) * s + c] and v = t[(r + 1) * s + c + 1] then p = p + 3
        end for
    end for
    k = (Abs(dark * 20 - s * s * 10) + s * s - 1) \ (s * s) - 1
    if k > 0 then p = p + k * 10
    return p
end function
' ---------- banner ----------

function clock(epoch as integer) as string
    d = CreateObject("roDateTime")
    d.FromSeconds(epoch)
    d.ToLocalTime()
    h = d.GetHours()
    ap = "AM"
    if h >= 12 then ap = "PM"
    h = h mod 12
    if h = 0 then h = 12
    mm = d.GetMinutes().toStr()
    if mm.len() < 2 then mm = "0" + mm
    return h.toStr() + ":" + mm + " " + ap
end function

sub showBanner()
    if m.cur = invalid then return
    ch = m.channels[m.idx]
    m.top.findNode("bnCh").text = ch.ch.toStr() + "   " + ch.name
    m.top.findNode("bnTitle").text = m.cur.title
    nx = ""
    if m.cur.nextTitle <> "" then nx = "Next: " + m.cur.nextTitle + "  at " + clock(m.cur.nextStart)
    m.top.findNode("bnNext").text = nx
    m.banner.visible = true
    tm = m.top.findNode("bannerTimer")
    tm.control = "stop"
    tm.control = "start"
end sub

sub onBannerTimer()
    m.banner.visible = false
end sub

' ---------- guide ----------

sub openGuide()
    m.guideOpen = true
    m.gTop = (m.idx \ 8) * 8
    m.gSel = m.idx - m.gTop
    m.gCol = 0
    m.banner.visible = false
    m.guide.visible = true
    buildGuide()
    drawGuide()
end sub

sub closeGuide()
    m.guideOpen = false
    m.guide.visible = false
end sub

' rows for the 8 channels from gTop: 3 hours of slots from now
sub buildGuide()
    cn = clockNow(0)
    m.gNow = cn.epoch
    m.gRows = []
    for r = m.gTop to m.gTop + 7
        if r < m.channels.count() then
            ch = m.channels[r]
            pool = getPool(ch.ch)
            row = { ch: ch.ch, name: ch.name, slots: [] }
            if ch.ch = 51 then row.slots.push({ start: m.gNow - 60, "stop": m.gNow + 10800, title: "Local weather", rated: false })
            for dd = 0 to 1
                if ch.ch = 51 then exit for
                for each sl in getDay(ch.ch, dd)
                    if sl.e > m.gNow and sl.s < m.gNow + 10800 then
                        row.slots.push({ start: sl.s, "stop": sl.e, title: pool.titles[sl.i], rated: false })
                    end if
                end for
            end for
            m.gRows.push(row)
        end if
    end for
end sub

function mkRect(x as integer, y as integer, w as integer, h as integer, color as string) as object
    r = CreateObject("roSGNode", "Rectangle")
    r.translation = [x, y]
    r.width = w
    r.height = h
    r.color = color
    return r
end function

function mkLabel(x as integer, y as integer, w as integer, h as integer, text as string, color as string) as object
    l = CreateObject("roSGNode", "Label")
    l.translation = [x, y]
    l.width = w
    l.height = h
    l.text = text
    l.color = color
    l.vertAlign = "center"
    l.wrap = false
    return l
end function

sub drawGuide()
    m.guide.removeChildrenIndex(m.guide.getChildCount(), 0)
    m.guide.appendChild(mkRect(0, 0, 1280, 720, "0x0A0A3AF2"))
    m.guide.appendChild(mkLabel(40, 14, 600, 44, "ARCHIVE TV  GUIDE", "0xFFD400FF"))
    if m.gNow > 0 then m.guide.appendChild(mkLabel(900, 14, 340, 44, clock(m.gNow), "0xFFFFFFFF"))
    x0 = 250
    gw = 1000
    span = 3 * 3600
    ' time header
    if m.gNow > 0 then
        for k = 0 to 5
            t = m.gNow + k * 1800
            m.guide.appendChild(mkLabel(x0 + (gw * k * 1800) \ span, 62, 160, 30, clock(t), "0xB0B0D0FF"))
        end for
    end if
    for r = 0 to m.gRows.count() - 1
        row = m.gRows[r]
        y = 100 + r * 70
        selRow = (r = m.gSel)
        bg = "0x1A1A5AFF"
        if selRow then bg = "0x2A2A8AFF"
        m.guide.appendChild(mkRect(30, y, 214, 62, bg))
        m.guide.appendChild(mkLabel(40, y, 200, 62, row.ch.toStr() + "  " + row.name, "0xFFFFFFFF"))
        ci = 0
        for each s in row.slots
            if s.stop > m.gNow then
                st = s.start
                if st < m.gNow then st = m.gNow
                x = x0 + (gw * (st - m.gNow)) \ span
                w = (gw * (s.stop - st)) \ span
                if x + w > x0 + gw then w = x0 + gw - x
                if w > 30 and x < x0 + gw then
                    col = "0x1A1A5AFF"
                    tc = "0xFFFFFFFF"
                    if selRow and ci = m.gCol then
                        col = "0xFFD400FF"
                        tc = "0x000000FF"
                    end if
                    m.guide.appendChild(mkRect(x, y, w - 3, 62, col))
                    txt = s.title
                    if s.rated = true then txt = "[R] " + txt
                    m.guide.appendChild(mkLabel(x + 8, y, w - 14, 62, txt, tc))
                end if
                ci = ci + 1
            end if
        end for
    end for
    m.guide.appendChild(mkLabel(40, 668, 1200, 36, "OK = watch    arrows = move    BACK = close", "0xB0B0D0FF"))
end sub

function slotCount(r as integer) as integer
    if r < 0 or r >= m.gRows.count() then return 0
    n = 0
    for each s in m.gRows[r].slots
        if s.stop > m.gNow then n = n + 1
    end for
    return n
end function

sub guideMove(dr as integer, dc as integer)
    if dr <> 0 then
        total = m.channels.count()
        gp = m.gTop + m.gSel + dr
        if gp < 0 then gp = total - 1
        if gp >= total then gp = 0
        newTop = (gp \ 8) * 8
        m.gSel = gp - newTop
        m.gCol = 0
        if newTop <> m.gTop then
            m.gTop = newTop
            buildGuide()
        end if
    else
        c = m.gCol + dc
        n = slotCount(m.gSel)
        if c < 0 then c = 0
        if c > n - 1 then c = n - 1
        if c < 0 then c = 0
        m.gCol = c
    end if
    drawGuide()
end sub

' ---------- keys ----------

function onKeyEvent(key as string, press as boolean) as boolean
    if not press then return false
    if m.sleepWarned then
        m.sleepAt = 0
        m.sleepMin = 0
        m.sleepWarned = false
    end if
    if m.menuOpen then return menuKey(key)
    if m.guideOpen then
        if key = "up" then
            guideMove(-1, 0)
        else if key = "down" then
            guideMove(1, 0)
        else if key = "left" then
            guideMove(0, -1)
        else if key = "right" then
            guideMove(0, 1)
        else if key = "OK" then
            idx = m.gTop + m.gSel
            closeGuide()
            tuneIdx(idx)
        else if key = "back" then
            closeGuide()
        end if
        return true
    end if
    if key = "up" or key = "fastforward" then
        tuneIdx(nextIdx(1))
        return true
    else if key = "down" or key = "rewind" then
        tuneIdx(nextIdx(-1))
        return true
    else if key = "OK" then
        openMenu()
        return true
    else if key = "options" then
        openMenu()
        return true
    else if key = "replay" then
        showBanner()
        return true
    end if
    return false
end function
