# Activity 06 checklist

- [ ] Read upstream AudioToolbox/CoreAudio diffs and all four owned patches.
- [ ] Rebuild patches against new lifetime behavior.
- [ ] Preserve one production audio-session owner.
- [ ] Add/adjust lifecycle regression tests where upstream behavior changes.
- [ ] Reverse-check every rebuilt patch.
- [ ] Run audio, voice, and audio-owner gates on required simulator lanes.
- [ ] Record separate physical-audio status.
- [ ] Commit only owned paths and report evidence.
