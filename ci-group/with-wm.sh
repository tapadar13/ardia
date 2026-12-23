#!/usr/bin/env bash
openbox > /dev/null 2>&1 &
sleep 1
xprop -root _NET_SUPPORTING_WM_CHECK | sed "s/^/window manager: /"
"$@"; code=$?
kill %1 2>/dev/null
exit $code
