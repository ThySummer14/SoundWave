//go:build ignore

package main

import (
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
)

func lerp(a, b, t float64) float64 { return a + (b-a)*t }

func clamp01(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

// Signed distance to a rounded rectangle centered at (cx, cy) with half-size (hw, hh) and corner radius r.
func sdRoundedRect(x, y, cx, cy, hw, hh, r float64) float64 {
	dx := math.Abs(x-cx) - (hw - r)
	dy := math.Abs(y-cy) - (hh - r)
	qx := math.Max(dx, 0)
	qy := math.Max(dy, 0)
	return math.Hypot(qx, qy) + math.Min(math.Max(dx, dy), 0) - r
}

func main() {
	outPath := "assets/icon_1024.png"
	if len(os.Args) > 1 {
		outPath = os.Args[1]
	}

	const N = 1024
	img := image.NewNRGBA(image.Rect(0, 0, N, N))

	// macOS Big Sur+ icon inset (~100px margin, 824x824 squircle-like rounded rect, r ~ 185)
	const cx, cy = 512.0, 512.0
	const hw, hh, cr = 412.0, 412.0, 185.0

	// 5 rounded equalizer bars
	type bar struct {
		x, hw, hh float64
	}
	bars := []bar{
		{312, 34, 96},
		{412, 34, 178},
		{512, 36, 232},
		{612, 34, 152},
		{712, 34, 86},
	}

	for y := 0; y < N; y++ {
		for x := 0; x < N; x++ {
			fx, fy := float64(x)+0.5, float64(y)+0.5

			// Base icon shape
			dBg := sdRoundedRect(fx, fy, cx, cy, hw, hh, cr)
			bgAlpha := clamp01(0.5 - dBg)
			if bgAlpha <= 0 {
				continue
			}

			// Airy light sky-white gradient background
			ty := clamp01((fy - (cy - hh)) / (2 * hh))
			tx := clamp01((fx - (cx - hw)) / (2 * hw))
			r := lerp(252, 230, ty*0.85+tx*0.15)
			g := lerp(253, 244, ty*0.85+tx*0.15)
			b := lerp(255, 255, ty)

			// Subtle inner radial glow at top-left
			distGlow := math.Hypot(fx-340, fy-300) / 560.0
			glow := math.Max(0, 1-distGlow)
			r = math.Min(255, r+glow*6)
			g = math.Min(255, g+glow*4)

			// Subtle soft inner border highlight
			if dBg > -8 && dBg < 0 {
				edge := clamp01(1 - math.Abs(dBg+2)/6)
				r = lerp(r, 255, edge*0.55)
				g = lerp(g, 255, edge*0.55)
				b = lerp(b, 255, edge*0.55)
			}

			// Soft drop shadow behind bars
			for _, br := range bars {
				dSh := sdRoundedRect(fx, fy-14, br.x, cy, br.hw+4, br.hh+4, br.hw+4)
				if dSh < 24 {
					sh := clamp01(1-dSh/24) * 0.10
					r = lerp(r, 0, sh)
					g = lerp(g, 110, sh)
					b = lerp(b, 220, sh)
				}
			}

			// Draw bars with vibrant Apple Blue -> Aqua Cyan vertical/horizontal gradient
			for _, br := range bars {
				dBar := sdRoundedRect(fx, fy, br.x, cy, br.hw, br.hh, br.hw)
				barAlpha := clamp01(0.5 - dBar)
				if barAlpha > 0 {
					bt := clamp01((fx-270)/480.0)*0.6 + clamp01((fy-(cy-230))/460.0)*0.4
					brR := lerp(0, 56, bt)
					brG := lerp(122, 198, bt)
					brB := lerp(255, 248, bt)
					r = lerp(r, brR, barAlpha)
					g = lerp(g, brG, barAlpha)
					b = lerp(b, brB, barAlpha)
				}
			}

			img.SetNRGBA(x, y, color.NRGBA{
				R: uint8(math.Round(r)),
				G: uint8(math.Round(g)),
				B: uint8(math.Round(b)),
				A: uint8(math.Round(bgAlpha * 255)),
			})
		}
	}

	f, err := os.Create(outPath)
	if err != nil {
		panic(err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		panic(err)
	}
}
