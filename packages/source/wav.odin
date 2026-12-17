package source

import "core:os"
import "core:strings"
import "sfft:audio_types"

MAX_DECODE_BYTES :: 256 * 1024 * 1024

Wav_Error :: enum {
	None = 0,
	IO_Error,
	Invalid_Header,
	Unsupported_Format,
	Too_Large,
	Empty_Audio,
}

@(private)
read_u16_le :: proc "contextless" (b: []u8, off: int) -> u16 {
	return u16(b[off]) | (u16(b[off+1]) << 8)
}

@(private)
read_u32_le :: proc "contextless" (b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off+1]) << 8) | (u32(b[off+2]) << 16) | (u32(b[off+3]) << 24)
}

@(private)
write_u16_le :: proc "contextless" (b: []u8, off: int, v: u16) {
	b[off] = u8(v & 0xff)
	b[off+1] = u8((v >> 8) & 0xff)
}

@(private)
write_u32_le :: proc "contextless" (b: []u8, off: int, v: u32) {
	b[off] = u8(v & 0xff)
	b[off+1] = u8((v >> 8) & 0xff)
	b[off+2] = u8((v >> 16) & 0xff)
	b[off+3] = u8((v >> 24) & 0xff)
}

decode_wav_bytes :: proc(data: []u8, label := "", allocator := context.allocator) -> (Source_Asset, Wav_Error) {
	if len(data) < 44 || len(data) > MAX_DECODE_BYTES {
		return {}, len(data) > MAX_DECODE_BYTES ? .Too_Large : .Invalid_Header
	}
	if string(data[0:4]) != "RIFF" || string(data[8:12]) != "WAVE" {
		return {}, .Invalid_Header
	}

	have_fmt := false
	audio_format: u16 = 0
	num_channels: u16 = 0
	sample_rate: u32 = 0
	bits_per_sample: u16 = 0

	data_offset := -1
	data_size := 0

	pos := 12
	for pos + 8 <= len(data) {
		chunk_id := string(data[pos : pos+4])
		chunk_size := int(read_u32_le(data, pos+4))
		body_pos := pos + 8
		if chunk_size < 0 || body_pos + chunk_size > len(data) {
			break
		}

		if chunk_id == "fmt " {
			if chunk_size < 16 {
				return {}, .Invalid_Header
			}
			audio_format = read_u16_le(data, body_pos)
			num_channels = read_u16_le(data, body_pos+2)
			sample_rate = read_u32_le(data, body_pos+4)
			bits_per_sample = read_u16_le(data, body_pos+14)
			// Handle WAVE_FORMAT_EXTENSIBLE (0xFFFE)
			if audio_format == 0xFFFE && chunk_size >= 40 {
				audio_format = read_u16_le(data, body_pos+24)
			}
			have_fmt = true
		} else if chunk_id == "data" {
			data_offset = body_pos
			data_size = chunk_size
		}

		padded := chunk_size + (chunk_size & 1)
		pos = body_pos + padded
	}

	if !have_fmt || data_offset < 0 {
		return {}, .Invalid_Header
	}
	if num_channels < 1 || num_channels > audio_types.MAX_CHANNELS || sample_rate == 0 {
		return {}, .Unsupported_Format
	}

	is_pcm16 := audio_format == 1 && bits_per_sample == 16
	is_pcm24 := audio_format == 1 && bits_per_sample == 24
	is_f32 := audio_format == 3 && bits_per_sample == 32
	if !is_pcm16 && !is_pcm24 && !is_f32 {
		return {}, .Unsupported_Format
	}

	bytes_per_sample := int(bits_per_sample) / 8
	bytes_per_frame := bytes_per_sample * int(num_channels)
	if bytes_per_frame <= 0 || data_size < bytes_per_frame {
		return {}, .Empty_Audio
	}

	frame_count := i64(data_size / bytes_per_frame)
	total_out_bytes := frame_count * i64(num_channels) * size_of(f32)
	if total_out_bytes <= 0 || total_out_bytes > MAX_DECODE_BYTES {
		return {}, .Too_Large
	}

	asset := Source_Asset{
		channel_count = int(num_channels),
		frame_count   = frame_count,
		sample_rate   = f64(sample_rate),
		path          = strings.clone(label, allocator),
		allocator     = allocator,
	}
	for ch := 0; ch < int(num_channels); ch += 1 {
		asset.channels[ch] = make([]f32, int(frame_count), allocator)
	}

	src := data[data_offset : data_offset+int(frame_count)*bytes_per_frame]
	for f := 0; f < int(frame_count); f += 1 {
		frame_off := f * bytes_per_frame
		for ch := 0; ch < int(num_channels); ch += 1 {
			soff := frame_off + ch*bytes_per_sample
			val: f32 = 0.0
			if is_pcm16 {
				raw := i16(read_u16_le(src, soff))
				val = f32(raw) / 32768.0
			} else if is_pcm24 {
				u := u32(src[soff]) | (u32(src[soff+1]) << 8) | (u32(src[soff+2]) << 16)
				if (u & 0x800000) != 0 {
					u |= 0xFF000000
				}
				val = f32(i32(u)) / 8388608.0
			} else if is_f32 {
				bits := read_u32_le(src, soff)
				val = transmute(f32)bits
				if !audio_types.is_finite_f32(val) {
					val = 0.0
				}
			}
			asset.channels[ch][f] = val
		}
	}

	return asset, .None
}

load_wav_file :: proc(path: string, allocator := context.allocator) -> (Source_Asset, Wav_Error) {
	file, open_err := os.open(path)
	if open_err != nil { return {}, .IO_Error }
	size, size_err := os.file_size(file)
	os.close(file)
	if size_err != nil { return {}, .IO_Error }
	if size > MAX_DECODE_BYTES { return {}, .Too_Large }
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return {}, .IO_Error
	}
	defer delete(data, context.temp_allocator)
	return decode_wav_bytes(data, path, allocator)
}

encode_wav_bytes :: proc(channels: [][]f32, frame_count: int, sample_rate: u32, float32 := true, allocator := context.allocator) -> ([]u8, bool) {
	ch_count := len(channels)
	if ch_count < 1 || ch_count > audio_types.MAX_CHANNELS || frame_count < 0 || sample_rate == 0 {
		return nil, false
	}

	bits_per_sample: u16 = float32 ? 32 : 16
	audio_fmt: u16 = float32 ? 3 : 1
	bytes_per_sample := int(bits_per_sample) / 8
	if u64(frame_count) > (u64(0xffffffff) - 36) / u64(ch_count * bytes_per_sample) { return nil, false }
	for channel in channels {
		if len(channel) < frame_count { return nil, false }
	}
	data_bytes := frame_count * ch_count * bytes_per_sample
	total_bytes := 44 + data_bytes

	buf := make([]u8, total_bytes, allocator)
	copy(buf[0:4], "RIFF")
	write_u32_le(buf, 4, u32(36 + data_bytes))
	copy(buf[8:12], "WAVE")
	copy(buf[12:16], "fmt ")
	write_u32_le(buf, 16, 16)
	write_u16_le(buf, 20, audio_fmt)
	write_u16_le(buf, 22, u16(ch_count))
	write_u32_le(buf, 24, sample_rate)
	write_u32_le(buf, 28, sample_rate * u32(ch_count*bytes_per_sample))
	write_u16_le(buf, 32, u16(ch_count * bytes_per_sample))
	write_u16_le(buf, 34, bits_per_sample)
	copy(buf[36:40], "data")
	write_u32_le(buf, 40, u32(data_bytes))

	pos := 44
	for f := 0; f < frame_count; f += 1 {
		for ch := 0; ch < ch_count; ch += 1 {
			s := audio_types.sanitize_f32(channels[ch][f])
			if float32 {
				write_u32_le(buf, pos, transmute(u32)s)
				pos += 4
			} else {
				clamped := audio_types.clamp_f32(s, -1.0, 1.0)
				pcm := i16(clamped * 32767.0)
				write_u16_le(buf, pos, u16(pcm))
				pos += 2
			}
		}
	}

	return buf, true
}

write_wav_file :: proc(path: string, channels: [][]f32, frame_count: int, sample_rate: u32, float32 := true) -> bool {
	bytes, ok := encode_wav_bytes(channels, frame_count, sample_rate, float32, context.temp_allocator)
	if !ok {
		return false
	}
	defer delete(bytes, context.temp_allocator)

	tmp_path := strings.concatenate({path, ".tmp"}, context.temp_allocator)
	defer delete(tmp_path, context.temp_allocator)

	if os.write_entire_file(tmp_path, bytes) != nil {
		return false
	}
	if os.rename(tmp_path, path) != nil {
		os.remove(tmp_path)
		return false // Never truncate the destination after an atomic replacement fails.
	}
	return true
}
