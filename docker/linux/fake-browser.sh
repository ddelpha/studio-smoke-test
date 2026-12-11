#!/bin/sh
# Stand-in for a real browser: Studio opens its apps in the system browser.
# We record each URL so the smoke test can check it actually answers.
echo "$(date +%s) $*" >> "${SMOKE_BROWSER_LOG:-/tmp/browser-urls.log}"
