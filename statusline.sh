#!/bin/sh
input=$(cat)

# ── Pill styling ──────────────────────────────────────────────────────
# A pill = rounded left cap + background-coloured padded text + rounded
# right cap. Caps are Nerd Font Powerline half-circles, emitted as octal
# UTF-8 so no editor can strip them:
#   \356\202\266 = U+E0B6 (left cap)   \356\202\264 = U+E0B4 (right cap)
# Caps are drawn with foreground = the pill's background colour, on the
# default terminal background. The spaces around the text while the
# background colour is active are the padding.
# Colours are SGR parameter strings: "2;R;G;B" (truecolor) or "5;N" (256).
# Truecolor is safe here — Warp sets COLORTERM=truecolor.
PILL_BG="2;66;70;90"   # #42465a — terminal bg (#3a3d4d) lifted half a step, hue kept
PILL_TEXT="5;250"      # light grey text inside pills
WARN_BG="5;208"        # orange background
WARN_FG="5;235"        # dark text for contrast on orange
DANGER_BG="5;196"      # red background
DANGER_FG="5;231"      # white text for contrast on red

# pill <bg-colour> <fg-colour> <text>
pill() {
  printf '\033[38;%sm\356\202\266\033[48;%sm\033[38;%sm%s\033[0m\033[38;%sm\356\202\264\033[0m' \
    "$1" "$1" "$2" "$3" "$1"
}

# ── Input parsing ─────────────────────────────────────────────────────
# One jq pass emits ready-to-eval shell assignments. Two jq helpers make
# every field independently fault-tolerant, so a single weird value can
# never collapse the whole bar (it used to: an empty display_name or a
# string-typed used_percentage threw, and you got a bare "claude" pill):
#   clean : strips C0 control bytes (U+0001-U+001F) from strings, so a
#           model name carrying raw escape sequences can't retitle your
#           window, clear the screen, or smuggle a hyperlink
#   num   : coerces anything (null, number, numeric string) to a number,
#           defaulting to 0 — `round` never sees a non-number again
# String fields go through @sh, which shell-quotes them, so the eval below
# is injection-safe; numeric fields are bare integers and need no quoting.
# All numeric work stays in jq (round, the reset countdown via `now`, the
# cost-to-cents conversion) to dodge locale-dependent shell printf rounding.
assignments=$(printf '%s' "$input" | jq -r '
  def clean: if type == "string" then gsub("[[:cntrl:]]"; "") else . end;
  def num:   (tostring | tonumber? // 0);
  "model="  + ((.model.display_name // "" | clean | split(" ")[0] // ""
               | if . == "" then "unknown" else . end | ascii_downcase) | @sh) + " " +
  "effort=" + ((.effort.level // "" | clean) | @sh) + " " +
  "pct="    + (.context_window.used_percentage | num | round | tostring) + " " +
  "window=" + (.context_window.context_window_size // 200000 | num | tostring) + " " +
  "rpct="   + (.rate_limits.five_hour.used_percentage
               | if . == null then "\"\"" else (num | round | tostring) end) + " " +
  "rem="    + (.rate_limits.five_hour.resets_at
               | if . == null then "\"\"" else ((num) - now | floor | tostring) end) + " " +
  "wpct="   + (.rate_limits.seven_day.used_percentage
               | if . == null then "\"\"" else (num | round | tostring) end) + " " +
  "wrem="   + (.rate_limits.seven_day.resets_at
               | if . == null then "\"\"" else ((num) - now | floor | tostring) end) + " " +
  "cents="  + (.cost.total_cost_usd
               | if . == null then "\"\"" else (num * 100 | round | tostring) end) + " " +
  "crem="   + (.prompt_cache
               | if . == null or .caching_observed != true then "\"\""
                 elif .warm == true and .expires_at != null then ((.expires_at | num) - now | floor | if . < 0 then 0 else . end | tostring)
                 else "0" end)
' 2>/dev/null)

# Empty result = malformed input or no jq → one plain pill: never a blank
# bar, never stderr spam, never a half-rendered line
if [ -z "$assignments" ]; then
  pill "$PILL_BG" "$PILL_TEXT" "claude"
  printf '\n'
  exit 0
fi

# Declare defaults first: documents the contract, keeps the script sane if a
# field is ever missing, and lets shellcheck see the vars the eval assigns.
# Values are jq-quoted (strings via @sh, numbers as bare integers), so the
# eval only ever assigns data — it can't execute it.
model='' effort='' pct=0 window=200000 rpct='' rem='' wpct='' wrem='' cents='' crem=''
eval "$assignments"

# Keep the braces: bash 3.2 mis-parses $var glued to a multibyte char
# (lead byte absorbed into the variable name) if the space is ever removed
[ -n "$effort" ] && model="${model} · ${effort}"

# Dynamic thresholds based on context window size
if [ "$window" -ge 1000000 ]; then
  # 1M window: orange above 15%, red above 35%
  warn=15
  danger=35
else
  # 200K window: orange above 30%, red above 60%
  warn=30
  danger=60
fi

# Context pill background: quiet by default, orange/red as usage climbs
if [ "$pct" -le "$warn" ]; then
  ctx_bg=$PILL_BG
  ctx_fg=$PILL_TEXT
elif [ "$pct" -le "$danger" ]; then
  ctx_bg=$WARN_BG
  ctx_fg=$WARN_FG
else
  ctx_bg=$DANGER_BG
  ctx_fg=$DANGER_FG
fi

# Rate limit pill: hourglass + 5h-window usage + time until the window
# resets (fields only present for subscribers after first API response)
rate_str=""
rate_bg=$PILL_BG
rate_fg=$PILL_TEXT
if [ -n "$rpct" ]; then
  # Same colours as the context pill: orange at 50%, red at 75%
  if [ "$rpct" -ge 75 ]; then
    rate_bg=$DANGER_BG; rate_fg=$DANGER_FG
  elif [ "$rpct" -ge 50 ]; then
    rate_bg=$WARN_BG; rate_fg=$WARN_FG
  fi
  # \342\217\263 = U+23F3 hourglass-with-flowing-sand emoji, octal UTF-8
  rate_str=$(printf '\342\217\263 %s%%' "$rpct")
  if [ -n "$rem" ] && [ "$rem" -gt 0 ]; then
    h=$(( rem / 3600 ))
    m=$(( (rem % 3600) / 60 ))
    if [ "$h" -gt 0 ]; then
      rate_str="${rate_str} · ${h}h$(printf '%02d' "$m")"
    else
      rate_str="${rate_str} · ${m}m"
    fi
  fi
fi

# Weekly rate limit pill: calendar + 7-day usage + time until reset
week_str=""
week_bg=$PILL_BG
week_fg=$PILL_TEXT
if [ -n "$wpct" ]; then
  if [ "$wpct" -ge 75 ]; then
    week_bg=$DANGER_BG; week_fg=$DANGER_FG
  elif [ "$wpct" -ge 50 ]; then
    week_bg=$WARN_BG; week_fg=$WARN_FG
  fi
  # \360\237\223\205 = U+1F4C5 calendar emoji, octal UTF-8
  week_str=$(printf '\360\237\223\205 %s%%' "$wpct")
  if [ -n "$wrem" ] && [ "$wrem" -gt 0 ]; then
    d=$(( wrem / 86400 ))
    h=$(( (wrem % 86400) / 3600 ))
    if [ "$d" -gt 0 ]; then
      week_str="${week_str} · ${d}d${h}h"
    else
      week_str="${week_str} · ${h}h$(printf '%02d' $(( (wrem % 3600) / 60 )))"
    fi
  fi
fi

# Prompt cache pill: time until the cached prefix goes cold (empty = caching
# not reported by the provider -> no pill). Orange under 20 min, red when cold.
# \342\231\273\357\270\217 = U+267B U+FE0F recycling emoji, octal UTF-8
cache_str=""
cache_bg=$PILL_BG
cache_fg=$PILL_TEXT
if [ -n "$crem" ]; then
  if [ "$crem" -le 0 ]; then
    cache_bg=$DANGER_BG; cache_fg=$DANGER_FG
    cache_str=$(printf '\342\231\273\357\270\217 cold')
  else
    [ "$crem" -lt 1200 ] && { cache_bg=$WARN_BG; cache_fg=$WARN_FG; }
    if [ "$crem" -ge 3600 ]; then
      cache_t="$(( crem / 3600 ))h$(printf '%02d' $(( (crem % 3600) / 60 )))"
    elif [ "$crem" -ge 60 ]; then
      cache_t="$(( crem / 60 ))m"
    else
      cache_t="<1m"
    fi
    cache_str=$(printf '\342\231\273\357\270\217 %s' "$cache_t")
  fi
fi

# Estimated API cost pill: what the session would cost at API rates
# (informational on a subscription — never an actual charge). Cost comes
# from jq as integer cents so the shell formats it with pure integer
# arithmetic — no printf %f, which breaks under comma-decimal locales.
cost_str=""
if [ -n "$cents" ]; then
  cost_str=$(printf '$%d.%02d' $(( cents / 100 )) $(( cents % 100 )))
fi

# Layout: uniform pills — model · context % · 5h limit · weekly limit ·
# prompt cache · est. cost (optional pills drop out when their data is absent)
out="$(pill "$PILL_BG" "$PILL_TEXT" "$model")  $(pill "$ctx_bg" "$ctx_fg" "${pct}%")"
[ -n "$rate_str" ] && out="$out  $(pill "$rate_bg" "$rate_fg" "$rate_str")"
[ -n "$week_str" ] && out="$out  $(pill "$week_bg" "$week_fg" "$week_str")"
[ -n "$cache_str" ] && out="$out  $(pill "$cache_bg" "$cache_fg" "$cache_str")"
[ -n "$cost_str" ] && out="$out  $(pill "$PILL_BG" "$PILL_TEXT" "$cost_str")"
printf '%s\n' "$out"
