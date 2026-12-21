# MCP tools in Banana

Ask Banana directly for anything its built-in tools handle. On iPhone, “When am I free tomorrow afternoon for 30 minutes?” uses the native availability tool. This works without selecting a connection, opening the tool picker or asking a Mac to call an MCP server. The selected model and the source of calendar data are independent. The native tool can use the existing calendar service and the model can still be on another device.

Choose **Tools** beside the assistant composer to use a specific connection for the next message. **Manage connections** in the chat menu and **Settings → Desktop Link → Connections** open setup. Desktop Link is available in builds with pairing enabled.

## Where a request goes

| Choice | Connection owner | What leaves the device | Who can stop it |
| --- | --- | --- | --- |
| Built-in tools | The initiating device | Banana uses the existing assistant and calendar routes | The current chat |
| Local connection | The device on which it was added | The tool inputs go to the named service with its credentials | The current chat or the owner removing the connection |
| Shared Mac connection | The selected Mac | The phone or tablet sends inputs to that Mac. The Mac contacts the service and returns text | The current chat, or the Mac owner revoking access |
| Local MCP client | Banana on the Mac | A separately authorized read returns Banana data to a local process | The Mac owner |

Adding a server on a phone makes it useful even when the Mac is unavailable. Use a Mac connection for a distinct resource, such as a build server on a private network that only the Mac can reach. A paired phone can get a build status without receiving the endpoint path or bearer token. The Mac must be awake with Banana running. Assistant inference follows the existing model choice independently. A local model can use a Mac-owned connection and a Mac model can use a phone-owned connection.

## Set up a server

Add a name, HTTPS MCP endpoint and optional bearer token. The device checks the service and saves the connection in a Keychain item scoped to the active assistant history owner, with synchronization disabled and device-only accessibility. There is a separate device scope for local history. Editing a saved connection resets its grants. Removing the connection clears affected selections and stops its watch. Servers requiring an interactive OAuth flow need an independently provisioned token.

On the Mac open a saved connection and select a paired device. Enable individual reads, then save. Only model-visible tools marked read-only and without a destructive hint qualify. These declarations come from the service. Grant access only to a trusted service and device. A paired client holding a grant can supply inputs to that read. The Mac enforces the tool grant independently of the assistant’s per-turn review.

On iPhone or iPad, select the shared source under the named Mac. Desktop Link uses the pinned peer key over a direct local network or Tailscale connection. A shared call cannot enroll an unknown client, switch to another Mac or use the cloud fallback. The Mac checks the current authorization and saved revision, rechecks the tool definition before sending, and checks access again before returning a result. Removing a grant or unpairing invalidates stale access. The last request on the Mac is kept in memory without its inputs or outputs. Revocation cannot recall data already returned to another device.

## Ask in chat

Selecting a service attaches it to one message, including the tool calls needed to finish the task. **Built-in tools** clears that choice before sending. The next ordinary question uses the usual Banana route, even in the same conversation. The model gets a bounded selection of relevant tool definitions and the current prompt. If you reattach the same service immediately, the same model can also use the previous question and answer in this chat. Inputs and results of a submitted turn can still be part of ordinary assistant history, including conversation sync where enabled. A synced conversation does not convey the credential, a device grant or the right to replay a request.

**Run tools automatically** starts on. This setting applies to connected tools used from Banana on this device and is stored separately for each history owner. Both reads and changes can run without another tap. Only select a connection you trust. The agent can use up to four calls per request. A repeated identical change in that request needs review. Pairing and granting access from the Mac are separate decisions. Grants are still restricted to specific read operations. Neither the setting nor a conversation grants inbound access to another app.

Switch automatic execution off in **Tools** or **Connections** to review calls. A request started in review mode stays there even if the preference changes. Check the service, sender, destination, model and inputs. Expand **Request details** for the raw operation and data. **Skip** ends the request. **Allow once** authorizes the displayed call. For a trusted read, the optional allowance covers the same operation with model-selected inputs for up to four calls total in this request. Changes need separate review while automatic execution is off. Stopping a call cannot undo server-side changes. Check the provider before retrying an uncertain write. An interrupted connected submission goes back to a draft instead of running automatically on recovery.

The composer shows **Auto** or **Ask** beside the attached service and host. The default removes a setup decision from built-in tasks. Keeping the selected host at the composer and the completed action beside the answer makes the destination and result inspectable. A return to built-in tools after each task prevents a prior attachment from capturing an unrelated question. Verify the transition by requesting a build via the Mac and then asking about free time in the same chat.

The visible reply stays in the thread with a disclosure for activity. Rich receipts and apps are retained in memory for recent calls on the initiating device. The history entry retains the operation and source. Each connected turn uses Banana’s Pi session. Replayed or resumed turns cannot inherit another turn’s permission.

## Apps and events

Local results can display a self-contained [MCP App](https://github.com/modelcontextprotocol/ext-apps/tree/main/specification/2026-01-26). Banana requests the tool’s declared UI resource, checks the URI, type and size and supplies that invocation’s input and result after initialization. The WebKit view blocks network traffic, external navigation, device permissions and extra tool invocations. Apps that depend on these capabilities may not render. Expand the receipt for the text result.

**Watch for changes** appears on local results when the server advertises the [MCP Events beta](https://github.com/modelcontextprotocol/ext-events/blob/main/specification/beta/events/events.mdx). Choose a pollable event and optional filters. Show its latest occurrence or repeat the approved read with fixed inputs once per new batch. Event contents cannot supply arguments. The originating chat owns the status and results. Another chat can stop the watch without revealing event data. Removing a connection or switching history owners ends it.

One watch runs on this device while Banana can execute. iOS can suspend it in the background. Watches end on quit. The client tracks cursors, detects stalled pages, remembers the latest 512 event IDs and signals gaps. **Restart watch** begins a new watch after a failure. Push delivery, custom event headers, remote watches and relayed app documents are outside this implementation.

## Connect a local agent on Mac

1. Turn on **Allow local apps to use Banana tools** and wait for the socket path.
2. Choose **Copy MCP configuration** and paste it into a trusted MCP host that accepts an `mcpServers` object. For hosts with separate command and argument fields, use `/usr/bin/nc` with `-U` and the socket path under **Connection command** as separate arguments.
3. Close the sheet. Keep a Banana window open to review requests. Verify the requested operation and arguments before choosing **Allow Once**. Deny any request you did not initiate.
4. Turn sharing off to disconnect all clients. Each new session gets a new socket path. Replace the old configuration when reconnecting.

The socket is inside a private directory accessible to the current user. Another process under the same account can request access. Banana cannot verify its identity. Discovery exposes tool definitions only. Requests are denied when there is no available main window or another sheet is open.

| Tool | Required arguments | Scope |
| --- | --- | --- |
| `find_free_time` | `date` | Openings on one date, optionally filtered by `after`, `before` and `durationMinutes` |
| `list_calendar_events` | `startDate`, `endDate` | Inclusive range with optional `query`, using the assistant's calendar sources |
| `search_mail` | `query` | Local thread search, including message content, only when mail is enabled in a build with mail support |

Dates use YYYY-MM-DD. Times use HH:mm. The server cannot send messages or edit records. Calendar reads can use the existing connected calendar service. The local client may forward results to its own provider.

## Verification

Run `../../tools/agents/xcode-lock.sh swift test` in `Packages/BananaMCP`. Run `node --test *.test.ts` in `tools/pi-host-proof/runtime` with `PI_UPSTREAM` pointing at the pinned Pi checkout. The bundled-session test exercises the shipped JavaScript with an in-memory database and a deterministic model. The Swift tests use simulated HTTPS and peer transports, a local socket and offscreen WebKit.

For device acceptance, grant one read to one of two paired devices. Verify the sibling device is denied. Approve one request, skip another and revoke while a read is pending. Confirm an offline Mac cannot redirect the request. Verify the same prompts with local and paired inference, relaunch to check credential retention and confirm a history sync transfers no new permissions.
