#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3Packages.pillow
"""
Convert Ghostty icon from blue tint to green tint.

This script shifts the hue of blue pixels to green while preserving
the grayscale elements (the terminal frame, ghost face, etc).

Run from project root: python3 images/convert_icon_to_green.py
"""

from PIL import Image
import colorsys
import os

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))

def rgb_to_hsv(r, g, b):
    """Convert RGB (0-255) to HSV (h: 0-360, s: 0-1, v: 0-1)"""
    r, g, b = r / 255.0, g / 255.0, b / 255.0
    h, s, v = colorsys.rgb_to_hsv(r, g, b)
    return h * 360, s, v

def hsv_to_rgb(h, s, v):
    """Convert HSV (h: 0-360, s: 0-1, v: 0-1) to RGB (0-255)"""
    h = h / 360.0
    r, g, b = colorsys.hsv_to_rgb(h, s, v)
    return int(r * 255), int(g * 255), int(b * 255)

def shift_blue_to_green(img):
    """
    Shift blue hues to green hues.
    Blue is around 200-240 degrees, green is around 90-150 degrees.
    We shift by approximately -90 to -120 degrees.
    """
    img = img.convert('RGBA')
    pixels = img.load()
    width, height = img.size

    for y in range(height):
        for x in range(width):
            r, g, b, a = pixels[x, y]

            # Skip fully transparent pixels
            if a == 0:
                continue

            h, s, v = rgb_to_hsv(r, g, b)

            # Shift blue pixels to green
            if s > 0.1 and 180 <= h <= 260:
                # Blue (~220) -> Green (~120), so shift by -100 degrees
                new_h = h - 100
                if new_h < 0:
                    new_h += 360

                # Make it darker and more subtle
                new_s = s * 0.8  # reduce saturation
                new_v = v * 0.85  # reduce brightness

                new_r, new_g, new_b = hsv_to_rgb(new_h, new_s, new_v)
                pixels[x, y] = (new_r, new_g, new_b, a)

            # Add subtle green tint to dark grayscale pixels (ghost dots)
            elif s <= 0.1 and v > 0.1 and v < 0.45:
                new_h = 120  # green hue
                new_s = 0.08  # very subtle tint
                new_r, new_g, new_b = hsv_to_rgb(new_h, new_s, v)
                pixels[x, y] = (new_r, new_g, new_b, a)

    return img

def main():
    source_dir = os.path.join(SCRIPT_DIR, "gnome")
    output_dir = os.path.join(SCRIPT_DIR, "gnome-green")

    os.makedirs(output_dir, exist_ok=True)

    # All the icon sizes we need
    sizes = [16, 32, 64, 128, 256, 512, 1024]

    # Use the largest source for best quality
    source_file = os.path.join(source_dir, "2048.png")

    if not os.path.exists(source_file):
        source_file = os.path.join(source_dir, "1024.png")

    print(f"Loading source: {source_file}")
    source_img = Image.open(source_file)

    print("Converting blue to green...")
    green_img = shift_blue_to_green(source_img)

    # Save all sizes
    for size in sizes:
        output_file = os.path.join(output_dir, f"{size}.png")
        resized = green_img.resize((size, size), Image.Resampling.LANCZOS)
        resized.save(output_file, "PNG")
        print(f"Saved: {output_file}")

    # Also save the full resolution
    full_output = os.path.join(output_dir, "2048.png")
    green_img.save(full_output, "PNG")
    print(f"Saved: {full_output}")

    print(f"\nDone! Green icons saved to {output_dir}/")

if __name__ == "__main__":
    main()
