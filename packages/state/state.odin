package state

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "sfft:parameters"

SCHEMA_VERSION :: 1
MAX_STATE_JSON_BYTES :: 1024 * 1024

Project_State :: struct {
	schema_version: int,
	params:         parameters.Param_Values,
	source_path:    string,
	seed:           u64,
	playing:        bool,
}

state_default :: proc() -> Project_State {
	return Project_State{
		schema_version = SCHEMA_VERSION,
		params         = parameters.param_defaults(),
		source_path    = "",
		seed           = 1337,
		playing        = false,
	}
}

@(private)
Serial_State :: struct {
	schema_version: int                `json:"schema_version"`,
	seed:           u64                `json:"seed"`,
	playing:        bool               `json:"playing"`,
	source_path:    string             `json:"source_path"`,
	parameters:     map[string]f32     `json:"parameters"`,
}

serialize_json :: proc(st: ^Project_State, allocator := context.allocator) -> ([]u8, bool) {
	if st == nil {
		return nil, false
	}

	pmap := make(map[string]f32, parameters.PARAM_COUNT, context.temp_allocator)
	defer delete(pmap)

	descs := parameters.PARAM_DESCRIPTORS
	for i := 0; i < parameters.PARAM_COUNT; i += 1 {
		pmap[descs[i].key] = st.params.values[i]
	}

	serial := Serial_State{
		schema_version = SCHEMA_VERSION,
		seed           = st.seed,
		playing        = st.playing,
		source_path    = st.source_path,
		parameters     = pmap,
	}

	bytes, err := json.marshal(serial, {pretty = false}, allocator)
	if err != nil {
		return nil, false
	}
	return bytes, true
}

deserialize_json :: proc(data: []u8, allocator := context.allocator) -> (Project_State, bool) {
	if len(data) == 0 || len(data) > MAX_STATE_JSON_BYTES {
		return {}, false
	}

	serial: Serial_State
	err := json.unmarshal(data, &serial, allocator = context.temp_allocator)
	if err != nil {
		return {}, false
	}
	defer delete(serial.parameters)
	defer if len(serial.source_path) > 0 { delete(serial.source_path, context.temp_allocator) }

	if serial.schema_version <= 0 || serial.schema_version > SCHEMA_VERSION {
		return {}, false
	}

	st := state_default()
	st.schema_version = serial.schema_version
	st.seed = serial.seed == 0 ? 1337 : serial.seed
	st.playing = serial.playing
	if len(serial.source_path) > 0 && len(serial.source_path) <= 4096 {
		st.source_path = strings.clone(serial.source_path, allocator)
	}

	for key, val in serial.parameters {
		if idx, ok := parameters.param_index_for_key(key); ok {
			st.params.values[idx] = parameters.param_sanitize_slot(idx, val)
		}
	}

	_ = fmt.sbprintf // keep fmt unused warning away if needed
	return st, true
}
