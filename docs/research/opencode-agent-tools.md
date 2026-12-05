# OpenCode v2.1.4 Agent Tools: Enabling Orb Spawning via HTTP Bridge

**Research Date:** November 3, 2026  
**OpenCode Version:** v2.1.4  
**Issue:** #78 - Research extension points for agent orb spawning

---

## Executive Summary

This research investigates extension points in OpenCode v2.1.4 that would allow an agent to spawn an "orb" (isolated container) via an HTTP bridge and return results back to the agent. Three primary extension points were identified:

1. **MCP Servers** - Can create a custom HTTP MCP server that exposes orb spawning as a tool
2. **Custom Tools** - Can directly invoke shell scripts via `Bun.$` to spawn orbs and return results
3. **Plugins** - Can hook into various events and execute arbitrary commands

**Recommendation:** The most straightforward approach is **Custom Tools** using `Bun.$` to invoke a shell script that spawns the orb. This provides direct control, clear result handling, and minimal complexity. MCP servers are the second-best option if a more structured tool interface is desired.

---

## Table of Contents

- [Overview](#overview)
- [Extension Point Analysis](#extension-point-analysis)
  - [MCP Servers](#mcp-servers)
  - [Custom Tools](#custom-tools)
  - [Plugins](#plugins)
- [Configuration and Code Shapes](#configuration-and-code-shapes)
- [Recommendation](#recommendation)
- [Limitations and Considerations](#limitations-and-considerations)

---

## Overview

OpenCode v2.1.4 is a coding agent that supports three main extension mechanisms:

1. **MCP Servers** (Model Context Protocol) - External tools that augment the agent's capabilities
2. **Custom Tools** - TypeScript/JavaScript functions that the LLM can call
3. **Plugins** - JavaScript modules that hook into OpenCode events

Each extension point has different characteristics regarding:
- How to invoke external processes
- Context and information available to the extension
- Result handling and return mechanisms

---

## Extension Point Analysis

### 1. MCP Servers (Model Context Protocol)

MCP servers represent the most structured and formal way to extend OpenCode. They expose tools and prompts as a standardized protocol.

#### Types of MCP Servers

**Local MCP Servers:**
- Run as external processes (via `command` array)
- Can be invoked with `bun`, `x`, or any command name
- Support environment variables
- Support working directory configuration (`cwd`)
- Have configurable timeout (default: 30 seconds)

**Remote MCP Servers:**
- Connect to external HTTP endpoints
- Support OAuth authentication (automatic or pre-registered)
- Support custom headers for API authentication
- Can be enabled per-agent for granular control

#### Configuration Options

**Local Server Example:**
```json
{
  "mcp": {
    "my-orb-spawner": {
      "type": "local",
      "command": ["bun", "x", "orb-spawner-server"],
      "enabled": true,
      "environment": {
        "ORB_API_URL": "http://localhost:8080"
      }
    }
  }
}
```

**Remote Server Example:**
```json
{
  "mcp": {
    "my-orb-service": {
      "type": "remote",
      "url": "https://orb-api.example.com/mcp",
      "enabled": true,
      "headers": {
        "Authorization": "Bearer {env:ORB_API_KEY}"
      }
    }
  }
}
```

#### Analysis for Orb Spawning Use Case

**Pros:**
- Structured interface for tool invocation
- Automatic tool discovery
- Well-defined error handling
- Can be enabled/disabled per-agent
- Supports OAuth authentication for remote services
- Supports environment variables and working directories

**Cons:**
- Requires running an MCP server process
- More complex setup than custom tools
- Results must conform to MCP tool response format
- Requires the agent to know how to invoke the tool

**Feasibility for Agent-to-Agent Orb Spawning:** ⚠️ **MODERATE**
- Can work but requires:
  - An MCP server that acts as an HTTP bridge
  - The agent to explicitly invoke the tool
  - Proper result serialization
  - Network connectivity for the bridge

#### Example MCP Server for Orb Spawning

To make this work, you'd need an MCP server that:
1. Accepts orb spawning requests
2. Makes HTTP calls to your orb infrastructure
3. Returns results in MCP format

This is essentially building a custom tool from scratch using the MCP protocol.

---

### 2. Custom Tools

Custom tools are TypeScript/JavaScript files that define functions the LLM can call directly. This is the most straightforward extension point for external process invocation.

#### Key Features

- Tools can be defined in `.opencode/tools/` (project) or `~/.config/opencode/tools/` (global)
- Tools can invoke **any script** via `Bun.$`
- Receive rich context:
  - `directory` - Session working directory
  - `worktree` - Git worktree root
  - `sessionID`, `agent`, `messageID` - Session metadata
  - `context` - Full request context
- Return values are passed directly to the agent
- Support TypeScript/JavaScript definitions
- Can be implemented in any language (via shell execution)

#### Tool Structure

```typescript
import { tool } from "@opencode-ai/plugin"

export default tool({
  description: "Spawn an isolated orb container via HTTP bridge",
  args: {
    command: tool.schema.string().describe("Command to run in the orb"),
    workingDirectory: tool.schema.string().optional().describe("Working directory for the orb")
  },
  async execute(args, context) {
    // Invoke orb-spawning script
    const result = await Bun.$`orbit spawn "${args.command}" --worktree=${context.worktree}`.text()
    return result
  }
})
```

#### Python Example via Shell

```typescript
import { tool } from "@opencode-ai/plugin"
import path from "path"

export default tool({
  description: "Run Python code in an isolated orb",
  args: {
    code: tool.schema.string().describe("Python code to execute")
  },
  async execute(args, context) {
    const scriptPath = path.join(context.worktree, ".opencode/tools/orb-python-runner.py")
    const result = await Bun.$`python3 ${scriptPath} "${args.code}"`.text()
    return result
  }
})
```

#### Analysis for Orb Spawning Use Case

**Pros:**
- Direct and explicit tool invocation
- Clear result handling (return value goes straight to agent)
- Can invoke any shell script
- Access to session context (worktree, directory, session info)
- Minimal setup - just create a TypeScript file
- Supports any language via shell execution
- Can replace built-in tools if needed

**Cons:**
- Tool name must be unique (conflicts with built-in tools take precedence)
- Requires TypeScript definition file
- Results must be stringified properly

**Feasibility for Agent-to-Agent Orb Spawning:** ✅ **HIGH**
- Most straightforward approach
- Clear contract between agent and tool
- Built-in context provides necessary information
- Results flow naturally to the agent

---

### 3. Plugins

Plugins are JavaScript/TypeScript modules that hook into OpenCode events and modify behavior.

#### Plugin Context

Plugins receive:
- `project` - Current project information
- `directory` - Working directory
- `worktree` - Git worktree path
- `client` - SDK client for AI interaction
- `$` - Bun's shell API for executing commands

#### Available Events

Plugins can subscribe to various events:

**Tool Events:**
- `tool.execute.before` - Modify tool arguments before execution
- `tool.execute.after` - Modify tool results after execution

**Shell Events:**
- `shell.env` - Inject environment variables into shell commands

**Session Events:**
- `session.created`, `session.updated`, `session.error`
- `session.compacted` - Customize context during compaction

**Command Events:**
- `command.executed` - After command execution

#### Example: Plugin to Spawn Orbs on Command

```typescript
export const OrbPlugin = async ({ $, worktree, directory }) => {
  return {
    command: {
      executed: async ({ command, output }) => {
        // Intercept command execution and spawn orb
        if (output.command.startsWith("orbit-spawn")) {
          const result = await Bun.$`orbit ${output.command}`.text()
          output.extraOrbResults = result
        }
      }
    },
    tool: {
      myorbtool: tool({
        description: "Spawn an orb",
        args: {},
        async execute(args, context) {
          const { worktree, directory } = context
          return await Bun.$`orbit spawn`.text()
        }
      })
    }
  }
}
```

#### Analysis for Orb Spawning Use Case

**Pros:**
- Hooks into existing execution flow
- Can intercept and modify commands
- Access to shell execution via `$`
- Can inject environment variables
- Can add custom tools

**Cons:**
- Less direct than custom tools
- More focused on interception/modification than pure invocation
- Result handling less straightforward
- Plugin lifecycle management needed

**Feasibility for Agent-to-Agent Orb Spawning:** ⚠️ **MODERATE**
- Can work but plugin model is more complex
- Better suited for command interception than direct tool invocation
- Can combine with custom tools for better results

---

## Configuration and Code Shapes

### Option 1: Custom Tools (Recommended)

**Project-level:**
```
.opencode/tools/orb-spawner.ts
```

```typescript
import { tool } from "@opencode-ai/plugin"
import path from "path"

export default tool({
  description: "Spawn an isolated orb container and execute commands in it",
  args: {
    command: tool.schema.string().describe("Shell command to execute in the orb"),
    workingDirectory: tool.schema.string().optional().describe("Working directory for the orb session"),
    context: tool.schema.string().optional().describe("Additional context for the orb")
  },
  async execute(args, context) {
    const scriptPath = path.join(context.worktree, ".opencode/tools/spawn-orb.sh")
    const command = args.workingDirectory 
      ? `cd "${args.workingDirectory}" && orbit "${args.command}"`
      : `orbit "${args.command}"`
    
    try {
      const result = await Bun.$`${command}`.text()
      return `Orb executed successfully:\n${result}`
    } catch (error) {
      return `Orb execution failed: ${error.message}`
    }
  }
})
```

**External script (spawn-orb.sh):**
```bash
#!/bin/bash
# Orbit spawns an orb container and returns results
# This script would interface with your orb infrastructure

ORBIT_URL="http://localhost:3000/api/orbs"
COMMAND="$1"

response=$(curl -s -X POST "$ORBIT_URL" \
  -H "Content-Type: application/json" \
  -d "{\"command\": \"$COMMAND\", \"context\": \"$ORBIT_WORKTREE\"}")

echo "$response"
```

---

### Option 2: MCP Server

**Configuration:**
```json
{
  "mcp": {
    "orb-mcp-bridge": {
      "type": "local",
      "command": ["bun", "x", "orb-mcp-server"],
      "enabled": true,
      "environment": {
        "ORB_API_ENDPOINT": "http://localhost:3000/api/orbs"
      }
    }
  }
}
```

**MCP Server Implementation** (simplified concept):
```typescript
// orb-mcp-server.ts - Would implement MCP protocol handlers
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js"

const server = new McpServer({
  name: "orb-spawner",
  version: "1.0.0"
})

server.tool("spawn-orb", {
  description: "Spawn an isolated orb container",
  inputSchema: {
    type: "object",
    properties: {
      command: { type: "string" }
    }
  }
}, async ({ command }) => {
  const result = await fetch('http://localhost:3000/api/orbs/spawn', {
    method: 'POST',
    body: JSON.stringify({ command })
  })
  return result.text()
})
```

---

### Option 3: Plugin + Custom Tools

**Plugin:**
```typescript
.opencode/plugins/orb-bridge.ts

export const OrbBridgePlugin = async ({ $, worktree }) => {
  return {
    "shell.env": ({ output }) => {
      output.env.ORBIT_WORKTREE = worktree
      output.env.ORBIT_API_KEY = process.env.ORBIT_API_KEY
    }
  }
}
```

**Tool:**
```typescript
.opencode/tools/orb-spawner.ts

import { tool } from "@opencode-ai/plugin"

export default tool({
  description: "Spawn an orb with full access to project context",
  args: {
    command: tool.schema.string().describe("Command to run in orb"),
    context: tool.schema.string().optional().describe("Additional context")
  },
  async execute(args, context) {
    const result = await Bun.$`orbit spawn --command="${args.command}" --worktree="${context.worktree}"`.text()
    return result
  }
})
```

---

## Recommendation

### Primary Recommendation: Custom Tools

Use **Custom Tools** as the primary extension point for orb spawning. Here's why:

1. **Directness**: Tool execution is explicit and clear
2. **Context Access**: Full access to session context (worktree, directory, etc.)
3. **Result Handling**: Results flow naturally from tool return value to agent
4. **Simplicity**: Minimal configuration, just create a `.ts` file
5. **Flexibility**: Can invoke any shell script or HTTP bridge

**Implementation Steps:**

1. Create `.opencode/tools/orb-spawner.ts`
2. Implement the tool using `tool()` helper
3. Use `Bun.$` to invoke the orb-spawning HTTP bridge
4. Return results directly to the agent
5. Optionally create shell scripts for actual orb invocation

### Secondary Option: MCP Server

Use MCP servers if you need:
- A more structured, protocol-based interface
- Multiple tools to be exposed as a cohesive service
- Integration with services that already speak MCP
- Per-agent tool enablement/disability

### Hybrid Approach

Combine plugins with custom tools for:
- Environment injection (via plugin)
- Command interception (via plugin)
- Tool definition (via custom tools)

This provides maximum flexibility and separation of concerns.

---

## Limitations and Considerations

### Context Limitations
- Custom tools receive `context.worktree` but not full workspace state
- Agent must explicitly invoke the tool; it won't run automatically
- Results are limited to strings (must serialize data appropriately)

### Security Considerations
- Tools can execute arbitrary commands (shell access)
- Consider sandboxing orb-spawning scripts
- Validate command arguments before execution
- Be cautious with what commands the agent is allowed to spawn

### Performance
- Each tool execution incurs network latency to the orb bridge
- Consider caching orb states if spawning repeatedly
- Set appropriate timeouts for long-running orb commands

### Testing
- Test tools in isolation first
- Verify error handling and result serialization
- Ensure orb bridge is available before agent attempts spawning

---

## Conclusion

OpenCode v2.1.4 provides three viable extension points for agent orb spawning:

1. **Custom Tools** - Most recommended for direct, simple implementation
2. **MCP Servers** - Best for structured, multi-tool services
3. **Plugins** - Best for interception and modification scenarios

For the specific use case of "agent spawns orb via HTTP bridge and returns results," **Custom Tools** using `Bun.$` to invoke a shell script is the most straightforward and maintainable approach.

---

*Research conducted by investigating official OpenCode documentation and source code.*
