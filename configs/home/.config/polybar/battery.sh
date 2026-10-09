#!/bin/sh
# polybar's internal/battery module gets stuck on stale charging state —
# known upstream bug (polybar/polybar#2649, #2756, #140), not fixed by
# poll-interval or restarting. Reading sysfs directly on a timer sidesteps
# it entirely, same approach as brightness-step/workspace-swipe elsewhere
# in this repo.

BAT=/sys/class/power_supply/BAT0
STATUS=$(cat "$BAT/status")
PERCENT=$(cat "$BAT/capacity")

case "$STATUS" in
    Charging)
        echo "%{F#4fd1c5}🔌 ${PERCENT}%%{F-}"
        ;;
    Full)
        echo "%{F#4fd1c5}🔋 full%{F-}"
        ;;
    *)
        if [ "$PERCENT" -le 15 ]; then
            echo "%{F#e65c00}🔋 ${PERCENT}%%{F-}"
        else
            echo "🔋 ${PERCENT}%"
        fi
        ;;
esac
