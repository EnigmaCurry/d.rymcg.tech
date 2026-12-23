// Package version is the bridge build version, overridable with -X.
package version

// Version is reported in MCP serverInfo. The Dockerfile sets it with -ldflags.
var Version = "0.1.0"
