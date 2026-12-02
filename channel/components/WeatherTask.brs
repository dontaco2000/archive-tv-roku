' Looks up a US ZIP (zippopotam.us) and fetches the forecast (Open-Meteo) + active alerts (weather.gov). No keys.
' Same data as the Archive TV app's weather (weather.dart); times come as unix seconds. Result field names are
' the original WeatherReport's (BrightScript keys are case-insensitive).
sub init()
    m.top.functionName = "go"
end sub

function getJson(url as string) as object
    x = CreateObject("roUrlTransfer")
    x.SetCertificatesFile("common:/certs/ca-bundle.crt")
    x.InitClientCertificates()
    x.SetUrl(url)
    x.AddHeader("User-Agent", "ArchiveTV-Roku")
    txt = x.GetToString()
    if txt = "" then return invalid
    return ParseJson(txt)
end function

function nz(v as dynamic) as float
    if v = invalid then return 0
    return v
end function

function pct(v as dynamic) as dynamic
    if v = invalid then return invalid
    return Int(v + 0.5)
end function

function at(a as dynamic, i as integer) as dynamic
    if a = invalid then return invalid
    if i >= a.count() then return invalid
    return a[i]
end function

sub go()
    z = getJson("https://api.zippopotam.us/us/" + m.top.zip)
    if z = invalid or z.places = invalid or z.places.count() = 0 then
        m.top.result = { ok: false, error: "ZIP " + m.top.zip + " not found" }
        return
    end if
    pl = z.places[0]
    lat = pl.latitude
    lon = pl.longitude
    place = pl["place name"] + ", " + pl["state abbreviation"]
    u = "https://api.open-meteo.com/v1/forecast?latitude=" + lat + "&longitude=" + lon
    u = u + "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,visibility,dew_point_2m,is_day"
    u = u + "&hourly=temperature_2m,weather_code,precipitation_probability"
    u = u + "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset,uv_index_max,wind_speed_10m_max"
    u = u + "&temperature_unit=fahrenheit&wind_speed_unit=mph&timezone=auto&timeformat=unixtime&forecast_days=7&forecast_hours=24"
    w = getJson(u)
    if w = invalid or w.current = invalid then
        m.top.result = { ok: false, error: "Weather service not answering" }
        return
    end if
    c = w.current
    h = w.hourly
    d = w.daily
    hours = []
    if h <> invalid and h.time <> invalid then
        for i = 0 to h.time.count() - 1
            hours.push({ t: h.time[i], temp: nz(at(h.temperature_2m, i)), code: Int(nz(at(h.weather_code, i)) + 0.5), rain: pct(at(h.precipitation_probability, i)) })
        end for
    end if
    days = []
    if d <> invalid and d.time <> invalid then
        for i = 0 to d.time.count() - 1
            days.push({ t: d.time[i], code: Int(nz(at(d.weather_code, i)) + 0.5), hi: nz(at(d.temperature_2m_max, i)), lo: nz(at(d.temperature_2m_min, i)), rain: pct(at(d.precipitation_probability_max, i)), sunrise: at(d.sunrise, i), sunset: at(d.sunset, i), uv: at(d.uv_index_max, i), wind: at(d.wind_speed_10m_max, i) })
        end for
    end if
    alerts = []
    a = getJson("https://api.weather.gov/alerts/active?point=" + lat + "," + lon)
    if a <> invalid and a.features <> invalid then
        for each f in a.features
            if f.properties <> invalid and f.properties.event <> invalid then
                hl = f.properties.headline
                if hl = invalid then hl = ""
                alerts.push({ event: f.properties.event, headline: hl })
            end if
        end for
    end if
    isDay = true
    if c.is_day = 0 then isDay = false
    m.top.result = {
        ok: true, place: place, zip: m.top.zip,
        temp: nz(c.temperature_2m), feels: nz(c.apparent_temperature), dew: nz(c.dew_point_2m),
        humidity: Int(nz(c.relative_humidity_2m) + 0.5), code: Int(nz(c.weather_code) + 0.5),
        windSpeed: nz(c.wind_speed_10m), windDir: nz(c.wind_direction_10m), gusts: c.wind_gusts_10m,
        pressure: nz(c.pressure_msl) * 0.02953, visibility: nz(c.visibility) / 1609.344,
        isDay: isDay, hours: hours, days: days, alerts: alerts
    }
end sub
