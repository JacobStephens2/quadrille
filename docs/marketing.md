# Quadrille product page

The [product page](https://quadrille.app/about/) lives in `web/about/`.
Opening [quadrille.app](https://quadrille.app/) still goes straight to the
workout log. The demo uses sample data in memory and makes no API requests.

## Preview and publish

Run this command from the repository root, then visit
[the local preview](http://127.0.0.1:8741/about/).

```sh
python3 -m http.server 8741 --bind 127.0.0.1 --directory web
```

Try changing the second set, logging it, changing or skipping the rest
interval, and completing the third set. Resetting or reloading should
bring back the original example. Check both a narrow and a wide screen.

`tool/deploy_web.sh` copies the page and all its assets into `build/web/about/`
after Flutter builds the app. The Deploy workflow runs it on pushes to `master`.
Keep GitHub’s repository homepage pointed at the product page. The Android
links follow the latest GitHub release, so mark APK releases as latest
and keep skill releases separate.

## Assets

- `web/branding/icon.svg` is the app mark.
- `web/about/fonts/` includes the Latin subsets of [Anton](https://fontsource.org/fonts/anton)
  and [DM Sans](https://fontsource.org/fonts/dm-sans) and their licenses.
- `web/about/deadlift.webp` is the hero image. It was created with built-in
  image generation, then encoded as WebP at quality 88.
- `web/about/preview.jpg` is the 1200 × 630 social preview. It uses the
  hero photo, the app mark and the headline without the navigation or buttons.

<details>
<summary>Hero image prompt</summary>

Wide cinematic photograph for the hero of a high-end strength-training app. Shoot a striking, tactile low-angle close-up in a dim, real powerlifting gym. One muscular adult athlete's chalk-dusted bare hand and forearm reaching from the top right, tightly wrapped in an anatomically correct overhand grip around the narrow knurled steel shaft of a loaded Olympic barbell, just before a deadlift. Knuckles and veins, dust on the black knurling and tiny floating chalk particles perfectly sharp, dynamic. A couple of massive, very dark charcoal bumper plates on the near end of that same bar at the far right cropped by the right edge, in perspective. The bar runs diagonally from deep in the center-left background toward the right foreground. Athlete in black gym clothes cropped to one forearm, hand and blurred leg. No faces. Gritty textured rubber gym floor. Dramatic single hard sidelight from the upper right with bright cool silver specular highlights on the steel, warm natural highlights on skin and a faint golden rim along the edge of the arm. Almost monochrome graphite shadows with subtly warm desaturated skin. Athletic editorial sports advertising, high contrast, beautifully photographed, realistic fine film grain. 2.2:1 wide horizontal composition. VERY IMPORTANT: the sharp focal point of the hand gripping the bar is at 71 percent across from the left and 49 percent of frame height. Leave the entire left 43 percent as deep empty, nearly black charcoal shadows with subtle diffuse out-of-focus gym background, reserved for separate website typography. Preserve physical proportions, the hand is large and dominant, arm exits the top edge. No straps, no gloves, no watches, no extra fingers, no disembodied limbs. No graphics, no typography, no branding, no text, no numbers, no logos, no watermarks. Deliver just the atmospheric photograph.

</details>
