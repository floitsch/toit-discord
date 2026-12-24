// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the TESTS_LICENSE file.

import discord
import encoding.json
import expect show *
import http
import log
import net

HELLO ::= {
  "op": discord.Gateway.OP-HELLO,
  "d": {"heartbeat_interval": 40_000},
}

READY ::= {
  "op": discord.Gateway.OP-DISPATCH,
  "s": 1,
  "t": "READY",
  "d": {
    "v": 10,
    "user": {"id": "1", "username": "bot", "discriminator": "0"},
    "guilds": [],
    "session_id": "session",
    "application": {
      "id": "2",
      "name": "bot",
      "description": "",
      "bot_public": false,
      "bot_require_code_grant": false,
      "verify_key": "",
      "flags": 0,
    },
  },
}

RESUMED ::= {
  "op": discord.Gateway.OP-DISPATCH,
  "s": 2,
  "t": "RESUMED",
  "d": {:},
}

main:
  network := net.open
  test-rejected network
  test-reconnect network
  network.close

/**
Runs a gateway that says hello, and then calls the $handler with the socket and
  the operation of the first message of the client.
Calls the $block with the URL of the gateway.
*/
with-gateway network/net.Interface handler/Lambda [block]:
  server-socket := network.tcp-listen 0
  server := http.Server --logger=(log.default.with-level log.FATAL-LEVEL) --max-tasks=3
  server-task := task::
    server.listen server-socket:: | request/http.RequestIncoming writer/http.ResponseWriter |
      socket := server.web-socket request writer
      // The client sends the resume request before it reads the hello message.
      socket.send (json.stringify HELLO)
      message := json.parse socket.receive
      handler.call socket message["op"]
  try:
    block.call "ws://localhost:$server-socket.local-address.port"
  finally:
    server-task.cancel
    server-socket.close

/** The gateway doesn't accept the session, because an intent isn't allowed. */
test-rejected network/net.Interface:
  connections := 0
  handler := :: | socket/http.WebSocket op/int |
    connections++
    socket.close --status-code=4014
  with-gateway network handler: | url/string |
    gateway := discord.Gateway --token="token" --logger=log.default
    expect-throw "Peer closed with code 4014":
      with-timeout --ms=5_000:
        gateway.connect-and-listen url --intents=0: null
  expect-equals 1 connections

/** The gateway closes a connection that it has accepted before. */
test-reconnect network/net.Interface:
  gateway-url := ""
  ops := []
  handler := :: | socket/http.WebSocket op/int |
    ops.add op
    if ops.size == 1:
      READY["d"]["resume_gateway_url"] = gateway-url
      socket.send (json.stringify READY)
      socket.close --status-code=4000
    else:
      socket.send (json.stringify RESUMED)
      socket.receive
  events := []
  with-gateway network handler: | url/string |
    gateway-url = url
    gateway := discord.Gateway --token="token" --logger=log.default
    with-timeout --ms=5_000:
      gateway.connect-and-listen url --intents=0: | event/discord.Event |
        events.add event.type
        if event is discord.EventResumed:
          expect-equals ["READY", "DISCONNECTED", "RESUMED"] events
          expect-equals [discord.Gateway.OP-IDENTIFY, discord.Gateway.OP-RESUME] ops
          // Stop listening.
          return
