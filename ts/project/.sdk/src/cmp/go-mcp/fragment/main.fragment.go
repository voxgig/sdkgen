package main

import (
	"context"
	// #ImportJson
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	sdk "GOMODULE"
)

func main() {
	transport := flag.String("transport", "stdio", "transport: stdio | http")
	addr := flag.String("addr", ":8080", "listen address for http transport")
	// #FilesFlag
	flag.Parse()

	// Configure from the environment, which a secrets vault can fill.
	// Unset -> nil config defaults.
	var opts map[string]any
	// #Options
	client, err := sdk.NewProjectNameSDK(opts)
	if err != nil {
		log.Print(err)
		if line := unsetLine(err); "" != line {
			log.Print(line)
		}
		os.Exit(1)
	}
	server := mcp.NewServer(
		&mcp.Implementation{
			Name:    "// <[SLOT:serverName]>",
			Version: "// <[SLOT:serverVersion]>",
		},
		nil,
	)
	registerTools(server, client)
	// #FilesTools

	switch *transport {
	case "stdio":
		if err := server.Run(context.Background(), &mcp.StdioTransport{}); err != nil {
			log.Fatalf("stdio server: %v", err)
		}
	case "http":
		handler := mcp.NewStreamableHTTPHandler(
			func(r *http.Request) *mcp.Server { return server },
			nil,
		)
		log.Printf("MCP streamable HTTP server listening on %s", *addr)
		if err := http.ListenAndServe(*addr, handler); err != nil {
			log.Fatalf("http server: %v", err)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown transport %q (want stdio | http)\n", *transport)
		os.Exit(2)
	}
}
