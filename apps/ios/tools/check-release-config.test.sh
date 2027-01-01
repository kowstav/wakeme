#!/bin/bash
# The Release guard refuses each unsafe configuration and lets a good one, and every Debug one, through.
cd "$(dirname "$0")"; failed=0
jwt() { printf 'h.%s.s' "$(printf '{"role":"%s"}' "$1" | base64 | tr '+/' '-_' | tr -d '=')"; }
check() { # expected exit code, what, then VAR=value…
  local want=$1 what=$2; shift 2
  env -i PATH="$PATH" CONFIGURATION=Release WAKEME_API_BASE_URL=https://api.example.com WAKEME_SUPABASE_URL=https://p.example.co \
    WAKEME_SUPABASE_ANON_KEY="$(jwt anon)" WAKEME_REVENUECAT_IOS_KEY=appl_x "$@" ./check-release-config.sh > /dev/null 2>&1
  local got=$?
  [ $got -eq "$want" ] && echo "ok   $what" || { echo "FAIL $what (exit $got, expected $want)"; failed=1; }
}
check 0 "a complete configuration"
check 0 "the newer publishable key format" WAKEME_SUPABASE_ANON_KEY=sb_publishable_abc
check 0 "no RevenueCat key is only a warning" WAKEME_REVENUECAT_IOS_KEY=
check 0 "Debug may use the local backend" CONFIGURATION=Debug WAKEME_API_BASE_URL=http://127.0.0.1:8787
check 1 "no API address" WAKEME_API_BASE_URL=
check 1 "plain HTTP" WAKEME_API_BASE_URL=http://api.example.com
check 1 "an address cut at // by an xcconfig comment" WAKEME_API_BASE_URL=https:
check 1 "no sign-in project" WAKEME_SUPABASE_URL=
check 1 "no sign-in key" WAKEME_SUPABASE_ANON_KEY=
check 1 "a secret key" WAKEME_SUPABASE_ANON_KEY=sb_secret_abc
check 1 "a service_role key" WAKEME_SUPABASE_ANON_KEY="$(jwt service_role)"
exit $failed
