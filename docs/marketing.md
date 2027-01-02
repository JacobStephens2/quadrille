# Quadrille product page

The [product page](https://quadrille.app/about/) lives in `web/about/`.
Opening [quadrille.app](https://quadrille.app/) still goes straight to the
workout log. The demo uses sample data in memory and makes no API requests.

The owner chose the paper log because it shows where Quadrille came from.
The layout takes its cues from the [original workout sheets](workout-sheet-photos/).
The design comparisons are preserved on the local branches
`prototype/marketing-page` and `prototype/set-entry`. The owner chose
inline entry to keep the numbers on the paper sheet.

## iOS beta requests

The [TestFlight form](https://quadrille.app/about/#testflight) sends only
the email address to `POST /api/testflight/requests` when a visitor submits.
If JavaScript is unavailable or the server cannot confirm a request, the
visitor can email the site owner directly. Keep that email link in sync with
the [server notification inbox](../server/README.md#testflight-requests).
The static preview below has no API. Test submissions against a local API
with a disposable database and mail delivery disabled.

## Preview and publish

Run this command from the repository root, then visit
[the local preview](http://127.0.0.1:8741/about/).

```sh
python3 -m http.server 8741 --bind 127.0.0.1 --directory web
```

Edit the underlined weight and reps on set two. Enter moves from weight to
reps, then logs the set. The check mark and **Log set 2** work too. Adjust or
skip the 90-second rest. Set three starts with the values you just logged.
Change them and check that set two stays intact. **Try again** and a page
reload both restore the sample. Check both a narrow and a wide screen.

`tool/deploy_web.sh` copies the page and all its assets into `build/web/about/`
after Flutter builds the app. The Deploy workflow runs it on pushes to `master`.
Keep GitHub’s repository homepage pointed at the product page. The Android
links follow the latest GitHub release, so mark APK releases as latest
and keep skill releases separate.

## Assets

- `web/branding/icon.svg` is the app mark.
- `web/about/fonts/` includes the Latin subsets of Caveat and DM Sans and
  their licenses. The grid, pencil and handwriting are rendered in the page.
- `web/about/paper-log.jpg` is the 1200 × 630 social preview of the sheet.
