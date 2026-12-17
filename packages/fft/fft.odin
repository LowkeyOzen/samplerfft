package fft

import "base:runtime"
import "core:math"

FFT_Plan :: struct {
	size:       int,
	bins:       int,
	bit_rev:    []int,
	twiddle_re: []f32,
	twiddle_im: []f32,
	work_re:    []f32,
	work_im:    []f32,
	allocator:  runtime.Allocator,
}

is_power_of_two :: proc "contextless" (n: int) -> bool {
	return n >= 4 && (n & (n - 1)) == 0
}

plan_create :: proc(n: int, allocator := context.allocator) -> (FFT_Plan, bool) {
	if !is_power_of_two(n) {
		return {}, false
	}

	p := FFT_Plan{
		size       = n,
		bins       = n/2 + 1,
		bit_rev    = make([]int, n, allocator),
		twiddle_re = make([]f32, n/2, allocator),
		twiddle_im = make([]f32, n/2, allocator),
		work_re    = make([]f32, n, allocator),
		work_im    = make([]f32, n, allocator),
		allocator  = allocator,
	}

	log2n := 0
	for temp := n; temp > 1; temp >>= 1 {
		log2n += 1
	}

	for i := 0; i < n; i += 1 {
		rev := 0
		x := i
		for b := 0; b < log2n; b += 1 {
			rev = (rev << 1) | (x & 1)
			x >>= 1
		}
		p.bit_rev[i] = rev
	}

	for k := 0; k < n/2; k += 1 {
		angle := -2.0 * math.PI * f64(k) / f64(n)
		p.twiddle_re[k] = f32(math.cos(angle))
		p.twiddle_im[k] = f32(math.sin(angle))
	}

	return p, true
}

plan_destroy :: proc(p: ^FFT_Plan) {
	if p == nil || p.size == 0 {
		return
	}
	delete(p.bit_rev, p.allocator)
	delete(p.twiddle_re, p.allocator)
	delete(p.twiddle_im, p.allocator)
	delete(p.work_re, p.allocator)
	delete(p.work_im, p.allocator)
	p^ = {}
}

@(private)
radix2_fft :: proc "contextless" (p: ^FFT_Plan, inverse: bool) {
	n := p.size
	re := p.work_re
	im := p.work_im
	tw_re := p.twiddle_re
	tw_im := p.twiddle_im

	for step := 2; step <= n; step <<= 1 {
		half := step >> 1
		tw_step := n / step
		for group := 0; group < n; group += step {
			for k := 0; k < half; k += 1 {
				tw_idx := k * tw_step
				wr := tw_re[tw_idx]
				wi := inverse ? -tw_im[tw_idx] : tw_im[tw_idx]

				i0 := group + k
				i1 := i0 + half

				xr := re[i1]
				xi := im[i1]
				tr := wr*xr - wi*xi
				ti := wr*xi + wi*xr

				ur := re[i0]
				ui := im[i0]
				re[i0] = ur + tr
				im[i0] = ui + ti
				re[i1] = ur - tr
				im[i1] = ui - ti
			}
		}
	}
}

forward_real :: proc "contextless" (p: ^FFT_Plan, input: []f32, out_re, out_im: []f32) {
	n := p.size
	if n == 0 || len(input) < n || len(out_re) < p.bins || len(out_im) < p.bins {
		return
	}

	for i := 0; i < n; i += 1 {
		rev := p.bit_rev[i]
		p.work_re[i] = input[rev]
		p.work_im[i] = 0.0
	}

	radix2_fft(p, false)

	for k := 0; k < p.bins; k += 1 {
		out_re[k] = p.work_re[k]
		out_im[k] = p.work_im[k]
	}
	// Real-input DFT has purely real DC and Nyquist bins
	out_im[0] = 0.0
	out_im[n/2] = 0.0
}

inverse_real :: proc "contextless" (p: ^FFT_Plan, in_re, in_im: []f32, output: []f32) {
	n := p.size
	if n == 0 || len(in_re) < p.bins || len(in_im) < p.bins || len(output) < n {
		return
	}

	// Reconstruct full conjugate-symmetric spectrum before bit-reversed copy
	half := n / 2
	for i := 0; i < n; i += 1 {
		rev := p.bit_rev[i]
		if rev == 0 {
			p.work_re[i] = in_re[0]
			p.work_im[i] = 0.0
		} else if rev == half {
			p.work_re[i] = in_re[half]
			p.work_im[i] = 0.0
		} else if rev < half {
			p.work_re[i] = in_re[rev]
			p.work_im[i] = in_im[rev]
		} else {
			mirror := n - rev
			p.work_re[i] = in_re[mirror]
			p.work_im[i] = -in_im[mirror]
		}
	}

	radix2_fft(p, true)

	inv_n := 1.0 / f32(n)
	for i := 0; i < n; i += 1 {
		output[i] = p.work_re[i] * inv_n
	}
}
