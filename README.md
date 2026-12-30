# Dictator

Talk instead of typing, anywhere in Windows. Press a key or mouse button, speak, and clean text appears in the box you are pointing at. Then change its tone with one click.

## Get it
Download **Dictator.exe** from the [latest release](https://github.com/dreambuildsjoinery/dictator/releases/latest) and open it. There is nothing to install. After that it updates itself.

You need an access code for the Dream Builds key, or your own Gemini key from [Google AI Studio](https://aistudio.google.com/apikey).

## For developers
- `src` is the Windows app (C#, .NET Framework 4.7.2, no packages). `bash build.sh` builds it with Mono.
- `tests/run.sh` runs the tests.
- `server` is the small Cloudflare Worker that lends the shared Gemini key to people with an access code. No key is in this repository. `GEMINI_API_KEY` and `ACCESS_CODES` are set as secrets in Cloudflare.
- Every push to `main` that changes the app is built, tested and released, and each installed copy picks it up. `VERSION` holds the main version number.
