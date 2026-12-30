package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/google/jsonschema-go/jsonschema"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	sdk "GOMODULE"
)

// <[SLOT:toolArgs]>

func registerTools(server *mcp.Server, client *sdk.ProjectNameSDK) {
	// <[SLOT:toolRegistrations]>
}

// entitySchema is the schema inferred from In, its entity limited to the
// entities the tool serves.
func entitySchema[In any](names ...string) *jsonschema.Schema {
	schema, err := jsonschema.For[In](nil)
	if err != nil {
		panic(err)
	}
	enum := make([]any, len(names))
	for i, name := range names {
		enum[i] = name
	}
	schema.Properties["entity"].Enum = enum
	return schema
}

func runOp(_ context.Context, client *sdk.ProjectNameSDK, op string, entity string, input map[string]any) (*mcp.CallToolResult, any, error) {
	ent, err := entityFor(client, entity)
	if err != nil {
		return opError(err)
	}

	var result any
	switch op {
	case "list":
		result, err = ent.List(input, nil)
	case "load":
		result, err = ent.Load(input, nil)
	case "create":
		result, err = ent.Create(input, nil)
	case "update":
		result, err = ent.Update(input, nil)
	case "patch":
		result, err = ent.Patch(input, nil)
	case "remove":
		result, err = ent.Remove(input, nil)
	default:
		return toolError(fmt.Sprintf("unknown op %q", op))
	}
	if err != nil {
		return opError(err)
	}

	data := extractData(result)
	// MCP requires structuredContent to be an object, so a list is wrapped.
	switch items := data.(type) {
	case []any:
		data = map[string]any{"items": items}
	case nil:
		if "list" == op {
			data = map[string]any{"items": []any{}}
		}
	}
	return answer(data)
}

// answer marshals data once: the MCP library sends structured content that is
// already bytes as it is, and the text is those bytes indented. No data has
// no structured content, as the library gives none for a nil value.
func answer(data any) (*mcp.CallToolResult, any, error) {
	structured, err := json.Marshal(data)
	if err != nil {
		return toolError(fmt.Sprintf("marshal: %v", err))
	}
	var text bytes.Buffer
	if err := json.Indent(&text, structured, "", "  "); err != nil {
		return toolError(fmt.Sprintf("marshal: %v", err))
	}
	res := &mcp.CallToolResult{
		Content: []mcp.Content{
			&mcp.TextContent{Text: text.String()},
		},
	}
	if data != nil {
		res.StructuredContent = json.RawMessage(structured)
	}
	return res, nil, nil
}

// entityFor dispatches on the lowercase entity name. The generator
// emits one `case "<name>":` per entity defined in the SDK model.
func entityFor(client *sdk.ProjectNameSDK, name string) (sdk.ProjectNameEntityBase, error) {
	switch strings.ToLower(name) {
	// <[SLOT:entityCases]>
	}
	return nil, fmt.Errorf("unknown entity %q", name)
}

// Data() already returns a copy, and only a list holds entities, so nothing
// else is walked or copied.
func extractData(x any) any {
	switch v := x.(type) {
	case sdk.Entity:
		return v.Data()
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			if ent, ok := item.(sdk.Entity); ok {
				out[i] = ent.Data()
			} else {
				out[i] = item
			}
		}
		return out
	}
	return x
}

// The variables the credential is read from.
// #CredentialVars

// The variables that set what a client is refused without.
// #RequiredVars

// opError is an operation's error as the SDK made it, and, after a refusal, a
// sentence naming the variables that are unset.
func opError(err error) (*mcp.CallToolResult, any, error) {
	if line := unsetLine(err); "" != line {
		return toolError(err.Error() + "\n" + line + ".")
	}
	return toolError(err.Error())
}

// unsetLine names the variables that are unset: the credential's after a 401 or
// 403, and all a client is refused without after such a refusal; else empty.
func unsetLine(err error) string {
	var sdkErr *sdk.ProjectNameError
	if !errors.As(err, &sdkErr) {
		return ""
	}
	names := []string{}
	switch {
	case "auth_required" == sdkErr.Code, "option_required" == sdkErr.Code:
		names = requiredVars
	case 401 == sdkErr.Status, 403 == sdkErr.Status:
		names = credentialVars
	}
	unset := []string{}
	for _, name := range names {
		if os.Getenv(name) == "" {
			unset = append(unset, name)
		}
	}
	switch last := len(unset) - 1; last {
	case -1:
		return ""
	case 0:
		return unset[0] + " is not set"
	default:
		return strings.Join(unset[:last], ", ") + " and " + unset[last] + " are not set"
	}
}

func toolError(msg string) (*mcp.CallToolResult, any, error) {
	return &mcp.CallToolResult{
		IsError: true,
		Content: []mcp.Content{
			&mcp.TextContent{Text: msg},
		},
	}, nil, nil
}

// hint is an MCP annotation that defaults to true unless stated.
func hint(b bool) *bool {
	return &b
}
