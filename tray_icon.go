package main

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
)

// generateTrayIconPNG creates a crisp 36x36 (18pt @2x Retina) template menu bar icon
// depicting five rounded equalizer bars in solid black on transparent background.
func generateTrayIconPNG() []byte {
	const size = 36
	img := image.NewNRGBA(image.Rect(0, 0, size, size))

	// Five equalizer bars: x start, width, height
	bars := [][3]int{
		{4, 4, 12},
		{10, 4, 22},
		{16, 4, 28},
		{22, 4, 18},
		{28, 4, 10},
	}

	black := color.NRGBA{R: 0, G: 0, B: 0, A: 255}
	for _, b := range bars {
		x0, w, h := b[0], b[1], b[2]
		y0 := (size - h) / 2
		y1 := y0 + h - 1
		r := w / 2
		for y := y0; y <= y1; y++ {
			for x := x0; x < x0+w; x++ {
				// Round top and bottom caps slightly
				inCorner := (y == y0 || y == y1) && (x == x0 || x == x0+w-1)
				if inCorner && r > 0 {
					continue
				}
				img.SetNRGBA(x, y, black)
			}
		}
	}

	var buf bytes.Buffer
	_ = png.Encode(&buf, img)
	return buf.Bytes()
}
