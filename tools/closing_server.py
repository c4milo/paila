"""A test-only h11 server that closes each connection after its 50th response (decision 26).

    python3 tools/closing_server.py

It binds 127.0.0.1 on a port that the system chooses, prints `listening on port <port>`, and
answers each request with 200 and the body `ok`. The 50th response of a connection carries
`connection: close` (RFC 9112 §9.6), and the server then closes the connection, so a client
must open another to go on.
"""

import asyncio

# The responses of one connection before the server closes it.
RESPONSES_PER_CONNECTION = 50
ANSWER = b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\n"


async def serve(reader, writer):
    answered = 0
    try:
        while answered < RESPONSES_PER_CONNECTION:
            await reader.readuntil(b"\r\n\r\n")
            answered += 1
            last = answered == RESPONSES_PER_CONNECTION
            writer.write(ANSWER + (b"connection: close\r\n" if last else b"") + b"\r\nok")
            await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError):
        pass
    writer.close()


async def main():
    server = await asyncio.start_server(serve, "127.0.0.1", 0)
    print(f"listening on port {server.sockets[0].getsockname()[1]}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
