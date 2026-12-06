# Security

AirControl controls the pointer and needs Camera and Accessibility access, so security reports are
welcome and taken seriously.

## Reporting a vulnerability

Please report privately via GitHub: **Security → Report a vulnerability** on
https://github.com/Jishan97/aircontrol/security/advisories/new

Please don't open a public issue for security problems. You'll get a reply as soon as possible.

## How releases are protected

- Releases are signed with a Developer ID (team `SBF4BT9C6Z`) and notarized by Apple.
- Updates are delivered with Sparkle and must carry a valid EdDSA signature. From version 1.0.1
  the update feed itself is signed too, and updates are verified before they're unpacked.
- Hand tracking runs on the Mac. Camera frames are never saved or uploaded.
