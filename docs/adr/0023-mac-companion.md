# ADR 0023: the Mac app is a companion with its own alarm clock

Accepted 2026-12-31. Status: implemented; tested on one Intel Mac (macOS 26.6). Signing, push from
Apple and a night on a real sleeping Mac are still open (see PROGRESS.md).

## Context

The product rings phones. A Mac is where many people plan their week, talk to friends and work, so
the app should be there, but a Mac is a poor alarm clock: it sleeps when closed, it is often muted
or plugged into headphones, and macOS has neither AlarmKit nor Family Controls. Mac Catalyst or
"Designed for iPad" would show the iPhone screens while the parts that matter (ringing, Focus)
silently did nothing.

## Decision

- **A native macOS 26 target** (`WakeMeMac`) that shares the screens, `WakeMeCore` and `WakeMeAPI`
  with the iPhone app. Platform parts live in `WakeMe/iOS` and `WakeMeMac`. Both use the bundle ID
  `app.wakeme.ios`, so one App Store listing and one Plus purchase cover both.
- **Never the primary device.** ADR 0007 stands: only the primary *phone* confirms a routine or
  receives a wake request. The server refuses a Mac as primary (422 `primary_must_be_a_phone`) and
  a database trigger enforces it. Friends are never told a wake-up is ready because of a Mac: it
  sends no installation receipts.
- **Rings by choice.** Account routines also ring on a Mac if the person turns that on. Until they
  choose, a Mac rings only when the account has no phone. Guest wake-ups set on a Mac ring there.
- **The app is the alarm clock.** Alarms are on disk and ring from the running app, with no
  network. The window can be closed; the menu bar item keeps it running, and "Open at login" is
  offered, never switched on by itself. "Keep this Mac awake" (off by default) holds off idle
  sleep only in the 12 hours before a wake-up. It can't stop sleep from a closed lid.
- **Late and missed are different.** A Mac that wakes within 15 minutes of an alarm still rings it.
  Later than that, it says the alarm was missed. If Wake Me isn't running, macOS shows a backup
  notification 5 seconds after the time; it is quieter than an alarm, and the app says so.
- **Honest words.** The app says "Rings on this Mac while it's awake", and its readiness screen
  shows volume, output device, notifications and login item as they really are.
- **Stop never waits**, for a challenge, the network or another window of the app, and it is
  separate from finishing a challenge, as on the phone. On a locked Mac the lock screen is likely to
  cover it, so the person has to unlock first; the ring length (5 minutes at most) is the limit
  there, and the readiness screen says so. Not tested yet on a locked Mac.
- A follow-up that comes due while its own alarm still rings waits its usual delay from Stop, so
  Stop brings quiet. Finishing a challenge on the Mac ends the Mac's own follow-up, not one the
  phone has already set.
- **Focus on a Mac is a timer.** Same finite sessions and friend requests as ADR 0014, but it
  blocks nothing, and doesn't claim to.
- **Signed out means signed out.** A device signed out from another device gets 403
  `device_signed_out` and can't register itself again without a new sign-in. It learns of this at its
  next sync (a push, opening the app, or every 30 minutes on a Mac) and then removes everything of
  that account, alarms included; until it connects, alarms already set still ring. Signing out on
  the device itself tells the server too, within 4 seconds or not at all when offline.
- **Someone always rings.** When the phone that rings is signed out, the server picks another phone.
  With no phone left, a Mac whose person never chose starts ringing at its next sync.
- **Mac App Store only.** Plus is sold through StoreKit, and one listing is simpler to keep honest.

## Consequences

- A Mac can be the only device on an account. The app then warns that nothing rings while it sleeps.
- Someone who turns ringing on for a Mac and has a phone hears both, and stops each one.
- Recordings play on a Mac from the app's own folder: a sandboxed app can't write to `Library/Sounds`.
  Backup notifications there use a built-in sound instead.

## Revisit when

macOS gains an alarm service for apps or Family Controls, or tests on sleeping Macs show the
15-minute limit is wrong.
