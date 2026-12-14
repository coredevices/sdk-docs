---
title: "Plugins for Index 01"
description: "How to write plugins for the Index 01."
guide_group: "plugins"
permalink: "/guides/plugins/targeting-index/"
menu: true
generate_toc: true
order: 3
---

You can use plugins to enhance the Index Agent (an LLM-based assistant) with new functionality and data. This guide will describe some of the currently supported use-cases and how they can be achieved.

## How plugins are used by the Index Agent

Plugins need to be designed with LLM interpretation in mind, as how you declare your plugin's interface will affect how effectively the agent can understand and use your plugin.

### How they're interpreted

Every plugin is adapted to a subset of the MCP spec, so the agent sees them as individual MCP servers.

- **Actions** are interpreted as tools and should be declared to give the agent a way to achieve a goal as part of a user's request.
- **Datasources** are intepreted as resources and should be declared to give the agent extra context to assist in using actions, **or** as a direct source of information to answer a question a user has.

Currently, if the plugin is enabled for the agent all actions and sources will be exposed.

### How they're discovered and used

All plugins are lazy-loaded, meaning the agent is only aware of the plugin name, description, tools, and their descriptions. There is also a secondary validation step to check the agent's work against the user's original request, ensuring the correct action is taken based on its description.

This means it's **very important** to provide a short LLM-appropriate description for your plugin and tools to ensure the agent understands their intended use from the top-level.

## Actions

Action declarations follow a slightly extended version of the `2020-12` JSON Schema, the same as MCP tool declarations. A simple example is as follows:

```json
{
  "name": "set_on",
  "description": "Turn a light, a room or the whole home on or off.",
  "parameters": {
    "type": "object",
    "properties": {
      "item":       { "type": "string", "enum": ["home_lights", "room_lights", "light"] },
      "instanceId": { "type": "string" },
      "on":         { "type": "boolean" }
    },
    "required": ["item", "instanceId", "on"]
  },
  "targets": [
    "home/home_lights/on",
    "home/room_lights/on",
    "home/light/on"
  ],
  "callerPermissions": [
    "HomeControl"
  ],
  "destructive": false,
  "requiresConfirmation": false
}
```

### Additional fields
- `destructive`: Indicates to the agent and the user that the operation is destructive and so requires extra care/scrutiny.
- `requiresConfirmation`: By default, this action will always require manual user confirmation, useful for e.g. unlocking a door. Actions also marked `destructive` will display the confirmation prompt in red.
- `targets`: Associates this action with a particular data source, e.g. state this action would change.
- `callerPermissions`: Permissions a watchapp requires to use the action, doesn't currently apply to the agent.


### Action responses

`ok` responses can have additional metadata alongside the `text` which hint to the app what kind of action was taken, termed 'semantic results'. These aren't exposed to the agent.

For example, a messaging plugin might return this on success:

```js
respond.ok({
  text: "Sent message to Sam.", // Agent sees this
  semanticResult: JSON.stringify({ type: "MESSAGE_SENT", recipientName: "Sam", text: "On my way" }), // App uses this for user-facing result
});
```

#### Possible semantic result types
| `type` | Required fields | Optional fields | Intended use |
|---|---|---|---|
| `TASK_CREATION` | `title` (string), `deadline` (ISO-8601 timestamp or `null`) | `notifyBeforeMillis` (number), `destination` (string) | Reminder or task created |
| `LIST_ITEM_CREATION` | `content` (string) | `listUsed`, `resolvedListId`, `destination` (strings), `remindAt` (ISO-8601 timestamp) | List item created |
| `ALARM_CREATION` | `fireTime` (local time) | — | Alarm set |
| `CALENDAR_EVENT_CREATION` | `title` (string), `startTime`, `endTime` (ISO-8601 timestamps) | `location` (string) | Calendar event created |
| `TIMER_CREATION` | `requestedDuration` (duration or `null`), `fireTime` (ISO-8601 timestamp) | — | Timer set |
| `SUPPORTING_DATA` | `summary` (string or `null`) | — | Data gathered for requested action |
| `MESSAGE_SENT` | `recipientName` (string) | `text`, `contactId` (strings, default `""`) | Instant message sent |
| `ACTION_LOGGED` | `toolName`, `title` (strings), `success` (boolean) | `body` (string, default `""`) | Code executed or other complex action taken |
| `GENERIC_SUCCESS` | — | — | Successfully took action |

If `semanticResult` isn't specified, the default is `GENERIC_SUCCESS`.

## Writing plugins for integrations (notes, reminders, agents)

Plugins intending to extend the built in functionality via integration into a new service can do so via a 'contract' - a combination of preset data source and action shapes which is detected by the app. Actions and sources following a contract will not be directly exposed to the agent, instead being indexed and used by the built-in actions for each use-case.

All contracts require a `<category>/configured` source, which indicates they are configured & ready (e.g. oauth is set up). An example of the data shape is as follows:

```json
{ "instances": [ { "instanceId": "main", "properties": { "configured": { "boolean": { "value": true } } } } ] }
```

### Notes

The notes contract requires a `create_note` action and `notes/configured` source:

```json
{
  "sources": [
    {
      "category": "notes",
      "items": ["configured"],
      "properties": { "configured": ["boolean"] },
      "supportsMultiple": false,
      "suggestedRefreshIntervalSec": 60
    }
  ],
  "actions": [
    {
      "name": "create_note",
      "description": "Save a plain-text note.",
      "parameters": {
        "type": "object",
        "properties": {
          "text": { "type": "string", "description": "The complete note text." }
        },
        "required": ["text"]
      }
    }
  ]
}
```

### Reminders and Lists

The reminders & lists contract requires the `create_reminder` action and `reminders/configured` source, but the `reminders/list` source is optional (for single-list/non-list based services).
If the target service requires e.g. a due time and none is specified, you can refuse via an `error` response.

```json
{
  "sources": [
    {
      "category": "reminders",
      "items": ["configured"],
      "properties": { "configured": ["boolean"] },
      "supportsMultiple": false,
      "suggestedRefreshIntervalSec": 60
    },
    {                                        // optional: lets the user pick a list
      "category": "reminders",
      "items": ["list"],
      "properties": { "name": ["shortText"] },
      "supportsMultiple": true,
      "suggestedRefreshIntervalSec": 900
    }
  ],
  "actions": [
    {
      "name": "create_reminder",
      "description": "Create a reminder, optionally due at a time and in a chosen list.",
      "parameters": {
        "type": "object",
        "properties": {
          "title":            { "type": "string" },
          "due_iso":          { "type": "string", "format": "date-time", "description": "ISO-8601 with offset. Sent only when there is a deadline." },
          "timezone":         { "type": "string", "description": "IANA zone id. Sent whenever due_iso is." },
          "notify_before_ms": { "type": "integer", "minimum": 0, "description": "Early-notification lead time. Sent only with due_iso." },
          "instanceId":       { "type": "string", "description": "List id from reminders/list. Omitted for the default list." }
        },
        "required": ["title"]
      },
      "targets": ["reminders/list"]          // optional: defaults to reminders/list
    }
  ]
}
```

### Agents

The agent contract requries a `send_to_agent` action and `agent/configured` source, but the `agent/chats` source is optional.

```json
{
  "sources": [
    {
      "category": "agent",
      "items": ["configured"],
      "properties": { "configured": ["boolean"] },
      "supportsMultiple": false,
      "suggestedRefreshIntervalSec": 60
    },
    {                                        // optional: lets the user pick a chat
      "category": "agent",
      "items": ["chats"],
      "properties": { "name": ["shortText"] },
      "supportsMultiple": true,
      "suggestedRefreshIntervalSec": 900
    }
  ],
  "actions": [
    {
      "name": "send_to_agent",
      "description": "Send a message to the external agent. Returns a receipt, not the agent's answer.",
      "parameters": {
        "type": "object",
        "properties": {
          "message": { "type": "string" },
          "chat_id": { "type": "string", "description": "instanceId from agent/chats. Omitted for the default chat." }
        },
        "required": ["message"]
      },
      "targets": ["agent/chats"]             // optional: defaults to agent/chats
    }
  ]
}
```

## Execution deadlines/constraints

The Index Agent is designed to be used for fast, simple actions and questions. Therefore, there are some strict constraints imposed on plugins to avoid long-running operations slowing down the experience;

- Action execution time is limited to 20 seconds per call
- Datasource read timeout is 10 seconds per read
- Repeated identical tool calls are not allowed (so design actions to enable repeat actions in one call if needed, e.g. polling)
- A maximum of 8 tool call steps per user request is imposed, including searching for and/or loading the plugin(s) used and reading individual data sources