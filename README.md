# dotfiles-termux

Android/Termux console foundation for reaching the Firstmate host (CT110) from a Galaxy Z Fold in DeX and a Xiaomi Pad 8 Pro. The intended route is **outbound** SSH over the existing Twingate path to the **already-running** Herdr session. Attachment is pending an atomic attach-only capability. There is no sshd or reverse SSH; local web access uses the managed loopback forwards described below.

## Status

| Source/CI | `make check` (lint, `bats tests` under dash and bash; runs in GitHub Actions) | Bootstrap idempotence and non-Termux refusal, argument/path/config handling, read-only status SSH, attach refusal without SSH, local clipboard behavior, file push/pull/pick/share/shot against fake transport, picker and share peers | Anything about Android, Termux, Herdr, Twingate or the real host |
