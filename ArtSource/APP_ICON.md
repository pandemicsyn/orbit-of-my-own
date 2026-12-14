# Independent Wings

[An Orbit of My Own](../PRODUCT.md) uses a brass orbit shaped like an O. A red and ivory [Swift](SHIPS.md) flies off on its own course. Two stars stand for the family’s two freighters. The former Navy captain wears the pin as a civilian merchant.

## Production files

The [1024 × 1024 master](../SpaceTrader/AppIcon.icon/Assets/Independent-Wings.png) is the opaque sRGB artwork approved on December 14, 2026. The [Icon Composer file](../SpaceTrader/AppIcon.icon/icon.json) uses one full-size layer. Xcode generates the platform masks and icon sizes at build time.

The [registry seal](../SpaceTrader/Assets.xcassets/registry.independent-wings.imageset/independent_wings.png) is a small copy for the license and captain’s log. To refresh it from the project root, run the following command.

```sh
sips -z 192 192 SpaceTrader/AppIcon.icon/Assets/Independent-Wings.png \
  --out SpaceTrader/Assets.xcassets/registry.independent-wings.imageset/independent_wings.png
```

## Artwork

The built-in OpenAI image generator combined two studies, an enamel orbital pin and a banking view of the [Kite Swift](../SpaceTrader/Assets.xcassets/ship.swift.docked.imageset/ship_swift_docked.png). Here is the final compositing prompt.

```text
Use case: compositing
Asset type: a single beautifully handcrafted enamel pin as one full-bleed square game icon.
Rework the FIRST image (the orbit pin) by replacing its large four-point ivory star at upper right with a sculpted miniature enamel version of the SECOND image's iconic Swift spacecraft. It is now one unified elegant vintage 1960s personal pilot pin pinned flush on a deep navy jacket. The gold orbital track is a fluid calligraphic O that ends at the engines of the ship curving out of the orbit, breaking free.
The spacecraft is IMPORTANT. Bold and large enough to see at tiny icon size. Make a super clean, simplified top view of the second reference's fork-tailed, swept-wing dart shape, solid ivory enamel outlined in gold, one bold vermilion red racing stripe, an amber teardrop canopy, two quite distinct flared dark teal fins. Aim its nose to 1 o'clock. It sits boldly diagonally across the right side of the gold circular orbit. Its size should be a full 43% of the icon height. Keep its tip well INSIDE the picture. No flames. It must be made of the same raised polished brass and inlaid vitreous enamel as the orbit.
Retain the round celadon-to-teal enamel planet with its cream crescent, and the pair of little companion dots from the original at lower left as two tiny four-point brass stars near each other. Simplify the interior, keeping a lot of open space. The whole object has crisp contours, strong silhouettes, high contrast, brushed and softly gleaming brass edges, a delicate contact shadow and rich color. Composition with the gravity of a real keepsake. Flat frontal viewpoint. Keep this single compact insignia centered and COMPLETELY within the square with at least 10% clear dark navy margin on each side including top and right. No backplate. No literal letters, text, logos, UI, watermark or frame; fill all four outer corners with dark navy. No stars or planets outside the pin.
```
