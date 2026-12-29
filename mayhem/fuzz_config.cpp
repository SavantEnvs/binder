// Fuzz harness for binder's --config file parser: binder::Config::read (source/config.cpp).
// The input bytes are the config file. Config::read reports a malformed file by throwing
// std::runtime_error (its documented error path, which binder's main would surface as a failed
// run), so that exception is the "rejected input" outcome here; anything else is a finding.
#include <config.hpp>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <stdexcept>
#include <string>
#include <unistd.h>

using binder::Config;

static std::string g_path;
static int g_fd = -1;
// Pristine (default-constructed) singleton state, restored before every input so the result of one
// input never depends on the previous one. Config's constructors are private, so copy the singleton
// before any input has touched it.
static Config *g_pristine = nullptr;

extern "C" int LLVMFuzzerInitialize(int *, char ***)
{
	const char *t = getenv("TMPDIR");
	g_path = std::string(t && *t ? t : "/tmp") + "/binder_config_XXXXXX";
	g_fd = mkstemp(&g_path[0]);
	if( g_fd < 0 ) abort();
	g_pristine = new Config(Config::get());
	return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	if( ftruncate(g_fd, 0) != 0 or lseek(g_fd, 0, SEEK_SET) != 0 ) abort();
	size_t off = 0;
	while( off < size ) {
		ssize_t w = write(g_fd, data + off, size - off);
		if( w <= 0 ) abort();
		off += (size_t)w;
	}

	Config &c = Config::get();
	c = *g_pristine;
	try {
		c.read(g_path);
	} catch( std::runtime_error const & ) {
		return -1; // malformed config: Config::read's own rejection
	}

	// Exercise the matchers that consume what was parsed. is_namespace_binding_requested throws
	// std::runtime_error by design when +/- namespace rules tie for a name (binder's main avoids it
	// via --bind/--skip), so a throw here is the config being rejected, like a Config::read throw.
	try {
	for( const char *s : {"a::b", "std::vector<int>", "ns::Cls", "f", ""} ) {
		(void)c.is_namespace_binding_requested(s);
		(void)c.is_namespace_skipping_requested(s);
		(void)c.is_module_local_requested(s);
		(void)c.is_function_binding_requested(s);
		(void)c.is_function_skipping_requested(s);
		(void)c.is_class_binding_requested(s);
		(void)c.is_class_skipping_requested(s);
		(void)c.is_enum_binding_requested(s);
		(void)c.is_enum_skipping_requested(s);
		(void)c.is_buffer_protocol_requested(s);
		(void)c.is_smart_holder_requested(s);
		(void)c.is_include_skipping_requested(s);
		(void)c.is_field_skipping_requested(s);
		(void)c.is_custom_trampoline_function_requested(s);
	}
	} catch( std::runtime_error const & ) {
		return -1;
	}
	(void)c.includes_code();
	return 0;
}
