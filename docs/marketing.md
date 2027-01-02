# Quadrille product page

The [product page](https://quadrille.app/about/) lives in `web/about/`.
Opening [quadrille.app](https://quadrille.app/) still goes straight to the
workout log. The demo uses sample data in memory and makes no API requests.

The owner chose the paper log because it shows where Quadrille came from.
The layout takes its cues from the [original workout sheets](workout-sheet-photos/).
The design comparison is preserved on the local branch `prototype/marketing-page`.

## Preview and publish

Run this command from the repository root, then visit
[the local preview](http://127.0.0.1:8741/about/).

```sh
python3 -m http.server 8741 --bind 127.0.0.1 --directory web
```

Check off set two on the sheet or use **Log set 2**. Adjust or skip the
90-second rest, log the last set, then choose **Try again**. Reloading also
resets the example. Check both a narrow and a wide screen.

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
