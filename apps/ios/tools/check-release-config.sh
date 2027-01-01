#!/bin/sh
# Build phase of the iPhone and Mac apps. A Release build that would talk to nobody, or in plain
# text, must not exist: it fails here with what to set, instead of failing for people later.
set -eu
[ "${CONFIGURATION:-}" = "Release" ] || exit 0
fail=0
problem() { echo "error: $1 Set it in apps/ios/Config/Secrets.xcconfig or on the xcodebuild command line." >&2; fail=1; }
is_https() { case "$1" in https://?*.?*) return 0 ;; *) return 1 ;; esac; }

is_https "${WAKEME_API_BASE_URL:-}" || problem "WAKEME_API_BASE_URL must be the HTTPS address of the production API (now: '${WAKEME_API_BASE_URL:-}')."
is_https "${WAKEME_SUPABASE_URL:-}" || problem "WAKEME_SUPABASE_URL must be the HTTPS address of the auth project (now: '${WAKEME_SUPABASE_URL:-}'); without it nobody can sign in."
[ -n "${WAKEME_SUPABASE_ANON_KEY:-}" ] || problem "WAKEME_SUPABASE_ANON_KEY (the publishable key) is empty; without it nobody can sign in."
case "${WAKEME_SUPABASE_ANON_KEY:-}" in sb_secret_*) problem "WAKEME_SUPABASE_ANON_KEY holds a secret key, which must never ship in an app." ;; esac
# The older key format is a JWT; its middle part names the role.
role=$(printf '%s' "${WAKEME_SUPABASE_ANON_KEY:-}" | cut -s -d. -f2 | tr '_-' '/+' | awk '{ while (length($0) % 4) $0 = $0 "="; print }' | base64 -D 2>/dev/null || true)
case "$role" in *service_role*) problem "WAKEME_SUPABASE_ANON_KEY holds the service_role key, which must never ship in an app." ;; esac
[ -n "${WAKEME_REVENUECAT_IOS_KEY:-}" ] || echo "warning: WAKEME_REVENUECAT_IOS_KEY is empty: Plus can't be bought in this build." >&2
exit $fail
