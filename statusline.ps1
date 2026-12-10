# Powerline "pill" status line for Claude Code - PowerShell port.
# Requires a Nerd Font (the pill caps are Powerline glyphs) and a
# truecolor-capable terminal such as Windows Terminal.
#
# Every non-ASCII character is emitted via [char] so this file stays
# pure ASCII: Windows PowerShell 5.1 reads BOM-less scripts in the
# system ANSI codepage and would mangle UTF-8 literals.

$ESC = [char]27
$CapL = [char]0xE0B6       # Powerline left half-circle cap
$CapR = [char]0xE0B4       # Powerline right half-circle cap
$Dot = [char]0xB7          # middle dot separator
$Hourglass = [char]0x23F3  # hourglass-with-flowing-sand emoji
# Calendar emoji sits outside the BMP, so a single [char] can't hold it
$Calendar = [char]::ConvertFromUtf32(0x1F4C5)
$Recycle = "$([char]0x267B)$([char]0xFE0F)"  # recycling emoji + emoji presentation

# -- Pill styling ------------------------------------------------------
# A pill = rounded left cap + background-coloured text + rounded right
# cap. Caps are drawn with foreground = the pill's background colour,
# on the default terminal background.
# Colours are SGR parameter strings: "2;R;G;B" (truecolor) or "5;N" (256).
$PILL_BG = '2;66;70;90'    # #42465a - tuned for a dark terminal theme
$PILL_TEXT = '5;250'       # light grey text inside pills
$WARN_BG = '5;208'         # orange background
$WARN_FG = '5;235'         # dark text for contrast on orange
$DANGER_BG = '5;196'       # red background
$DANGER_FG = '5;231'       # white text for contrast on red

function Pill($bg, $fg, $text) {
    "${ESC}[38;${bg}m${CapL}${ESC}[48;${bg}m${ESC}[38;${fg}m${text}${ESC}[0m${ESC}[38;${bg}m${CapR}${ESC}[0m"
}

# -- Input parsing -----------------------------------------------------
# Claude Code pipes a JSON object via stdin on each update.
try {
    $data = $input | Out-String | ConvertFrom-Json
} catch {
    $data = $null
}

# Bad/missing input -> one plain pill: never a blank bar, never a
# half-rendered line
if ($null -eq $data) {
    Write-Host (Pill $PILL_BG $PILL_TEXT 'claude')
    exit 0
}

# Strip C0 control bytes from any string so a value carrying raw escape
# sequences can't retitle the window, clear the screen, or smuggle a link
function Clean($s) { "$s" -replace '[\x00-\x1F]', '' }

# Coerce a field to a number while keeping "absent" distinct: $null stays
# $null, junk becomes $null, numbers and numeric strings convert. A bare
# -as [double] would turn $null into 0.0 - which made optional pills
# (rate limit, cost) render as 0% / $0.00 instead of being omitted
function Num($v) { if ($null -eq $v) { $null } else { $v -as [double] } }

# Model: first word of the display name, lowercased (e.g. "opus")
$model = ((Clean $data.model.display_name) -split ' ')[0].ToLower()
if ([string]::IsNullOrEmpty($model)) { $model = 'unknown' }

# Effort level appended when present (e.g. "opus . high")
$effort = Clean $data.effort.level
if (-not [string]::IsNullOrEmpty($effort)) { $model = "$model $Dot $effort" }

# Num coerces null/number/numeric-string safely, so Round/comparisons
# never throw on an unexpected type
$used = Num $data.context_window.used_percentage
if ($null -eq $used) { $used = 0 }
$pct = [int][math]::Round($used)
$window = Num $data.context_window.context_window_size
if ($null -eq $window) { $window = 200000 }

# Dynamic thresholds based on context window size
if ($window -ge 1000000) {
    # 1M window: orange above 15%, red above 35%
    $warn = 15
    $danger = 35
} else {
    # 200K window: orange above 30%, red above 60%
    $warn = 30
    $danger = 60
}

# Context pill background: quiet by default, orange/red as usage climbs
if ($pct -le $warn) {
    $ctx_bg = $PILL_BG; $ctx_fg = $PILL_TEXT
} elseif ($pct -le $danger) {
    $ctx_bg = $WARN_BG; $ctx_fg = $WARN_FG
} else {
    $ctx_bg = $DANGER_BG; $ctx_fg = $DANGER_FG
}

# Rate limit pill: hourglass + 5h-window usage + time until the window
# resets (fields only present for subscribers after first API response)
$rate_str = ''
$rate_bg = $PILL_BG
$rate_fg = $PILL_TEXT
$rpct = Num $data.rate_limits.five_hour.used_percentage
if ($null -ne $rpct) {
    $rpct = [int][math]::Round($rpct)
    # Same colours as the context pill: orange at 50%, red at 75%
    if ($rpct -ge 75) {
        $rate_bg = $DANGER_BG; $rate_fg = $DANGER_FG
    } elseif ($rpct -ge 50) {
        $rate_bg = $WARN_BG; $rate_fg = $WARN_FG
    }
    $rate_str = "$Hourglass ${rpct}%"
    $resets = Num $data.rate_limits.five_hour.resets_at
    if ($null -ne $resets) {
        $rem = [long]$resets - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($rem -gt 0) {
            $h = [math]::Floor($rem / 3600)
            $m = [math]::Floor(($rem % 3600) / 60)
            if ($h -gt 0) {
                $rate_str += " $Dot ${h}h$('{0:d2}' -f [int]$m)"
            } else {
                $rate_str += " $Dot ${m}m"
            }
        }
    }
}

# Weekly rate limit pill: calendar + 7-day usage + time until reset
$week_str = ''
$week_bg = $PILL_BG
$week_fg = $PILL_TEXT
$wpct = Num $data.rate_limits.seven_day.used_percentage
if ($null -ne $wpct) {
    $wpct = [int][math]::Round($wpct)
    if ($wpct -ge 75) {
        $week_bg = $DANGER_BG; $week_fg = $DANGER_FG
    } elseif ($wpct -ge 50) {
        $week_bg = $WARN_BG; $week_fg = $WARN_FG
    }
    $week_str = "$Calendar ${wpct}%"
    $wresets = Num $data.rate_limits.seven_day.resets_at
    if ($null -ne $wresets) {
        $wrem = [long]$wresets - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($wrem -gt 0) {
            $d = [math]::Floor($wrem / 86400)
            $h = [math]::Floor(($wrem % 86400) / 3600)
            if ($d -gt 0) {
                $week_str += " $Dot ${d}d${h}h"
            } else {
                $m = [math]::Floor(($wrem % 3600) / 60)
                $week_str += " $Dot ${h}h$('{0:d2}' -f [int]$m)"
            }
        }
    }
}

# Prompt cache pill: time until the cached prefix goes cold. No pill when
# the provider doesn't report caching. Orange under 20 min, red when cold.
$cache_str = ''
$cache_bg = $PILL_BG
$cache_fg = $PILL_TEXT
$pc = $data.prompt_cache
if ($null -ne $pc -and $pc.caching_observed -eq $true) {
    $crem = 0
    $expires = Num $pc.expires_at
    if ($pc.warm -eq $true -and $null -ne $expires) {
        $crem = [long]$expires - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    }
    if ($crem -le 0) {
        $cache_bg = $DANGER_BG; $cache_fg = $DANGER_FG
        $cache_str = "$Recycle cold"
    } else {
        if ($crem -lt 1200) { $cache_bg = $WARN_BG; $cache_fg = $WARN_FG }
        if ($crem -ge 3600) {
            $cache_t = "$([math]::Floor($crem / 3600))h$('{0:d2}' -f [int][math]::Floor(($crem % 3600) / 60))"
        } elseif ($crem -ge 60) {
            $cache_t = "$([math]::Floor($crem / 60))m"
        } else {
            $cache_t = '<1m'
        }
        $cache_str = "$Recycle $cache_t"
    }
}

# Estimated API cost pill: what the session would cost at API rates
# (informational on a subscription - never an actual charge). Cost is
# converted to integer cents and formatted with integer arithmetic so
# the output stays invariant under comma-decimal cultures.
$cost_str = ''
$cost = Num $data.cost.total_cost_usd
if ($null -ne $cost) {
    $cents = [long][math]::Round($cost * 100)
    $cost_str = '${0}.{1:d2}' -f [long][math]::Floor($cents / 100), [int]($cents % 100)
}

# Layout: uniform pills - model . context % . 5h limit . weekly limit .
# prompt cache . est. cost (optional pills drop out when data is absent)
$out = "$(Pill $PILL_BG $PILL_TEXT $model)  $(Pill $ctx_bg $ctx_fg "${pct}%")"
if ($rate_str) { $out += "  $(Pill $rate_bg $rate_fg $rate_str)" }
if ($week_str) { $out += "  $(Pill $week_bg $week_fg $week_str)" }
if ($cache_str) { $out += "  $(Pill $cache_bg $cache_fg $cache_str)" }
if ($cost_str) { $out += "  $(Pill $PILL_BG $PILL_TEXT $cost_str)" }
Write-Host $out
