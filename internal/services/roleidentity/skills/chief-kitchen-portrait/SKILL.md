---
name: chief-kitchen-portrait
description: Create one transparent pixel-art kitchen character and a short functional display name for a Chief task role.
---

# Chief kitchen portrait

Return one role identity matching the [response schema](response-schema.json). Treat the usage scenario as subject matter for naming the role. Write the name in the requested language, concise enough to read below a small portrait. Choose a recognizable responsibility such as “Release reviewer” or “发布检查员”.

Draw one original kitchen worker from the chest up, in the visual language of a low-resolution RPG character. Use a distinctive silhouette, a limited palette, a strong outline and two or three hard shades per material. A toque, kerchief, apron or a utensil held close to the body can distinguish the person. Let the figure fill most of the canvas with some transparent space around the head and shoulders. Leave the surroundings transparent. Keep text, scenery, frames and other figures out of the artwork.

Encode the portrait as 32 rows of 32 ASCII pixels, top to bottom. A period is transparent. Digits 0–9 and lowercase letters a–f index up to 16 colors in the palette, starting at zero. Write each color as #RRGGBB. Check the row widths, palette indices and silhouette before returning the object.

For “Review changes before a release and find possible regressions” in English, the example pairs the name “Release reviewer” with a saucier in a toque and neckerchief. Use the new scenario to choose a name and an individual appearance.

[Example identity](example.json) · [Rendered portrait](example.png)
