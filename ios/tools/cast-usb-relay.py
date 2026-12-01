import asyncio
import json
import socket
import ssl
import struct
import sys

tv, cert, key = sys.argv[1:4]
video = audio = feedback = 0
checkpoints = {}
media = None
media_client = None
control_active = False

def varint(x):
    result = bytearray()
    while x >= 128:
        result.append((x & 127) | 128)
        x >>= 7
    result.append(x)
    return result

def read_varint(data, offset):
    result = 0
    for shift in range(0, 32, 7):
        b = data[offset]
        offset += 1
        result |= (b & 127) << shift
        if b < 128:
            return result, offset
    raise ValueError('invalid Cast envelope')

def route_answer(data):
    global media
    offset = 0
    while offset < len(data):
        head = offset
        tag, offset = read_varint(data, offset)
        length, offset = read_varint(data, offset)
        if tag & 7 == 0:
            continue
        if tag & 7 != 2 or offset + length > len(data):
            return data
        end = offset + length
        if tag == (6 * 8 + 2):
            fields = json.loads(data[offset:end])
            if fields.get('type') == 'ANSWER' and 'answer' in fields:
                answer = fields['answer']
                port = answer['udpPort']
                if media:
                    asyncio.get_running_loop().remove_reader(media)
                    media.close()
                media = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                media.setblocking(False)
                media.connect((tv, port))
                asyncio.get_running_loop().add_reader(media, from_tv_media)
                print('TV negotiated codecs', sorted(answer['sendIndexes']), 'and UDP', port, flush=True)
                answer['udpPort'] = 18011
                payload = json.dumps(fields, separators=(',', ':')).encode()
                return data[:head] + varint(tag) + varint(len(payload)) + payload + data[end:]
        offset = end
    return data

async def control_forward(reader, writer, return_path=False):
    while True:
        length = struct.unpack('>I', await reader.readexactly(4))[0]
        if length > 65536:
            raise ValueError('oversized Cast envelope')
        packet = await reader.readexactly(length)
        if return_path:
            packet = route_answer(packet)
        writer.write(struct.pack('>I', len(packet)) + packet)
        await writer.drain()

async def handle_cast(reader, writer):
    global control_active, video, audio, feedback
    if control_active:
        writer.close()
        return
    control_active = True
    video = audio = feedback = 0
    checkpoints.clear()
    output = None
    connections = []
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    try:
        receiver, output = await asyncio.wait_for(asyncio.open_connection(tv, 8009, ssl=context), 5)
        print('iPad Cast control connected', flush=True)
        connections = [asyncio.create_task(control_forward(reader, output)),
                       asyncio.create_task(control_forward(receiver, writer, True))]
        done, _ = await asyncio.wait(connections, return_when=asyncio.FIRST_COMPLETED)
        for task in done:
            if task.exception() and not isinstance(task.exception(), asyncio.IncompleteReadError):
                raise task.exception()
    except (OSError, ValueError, IndexError, TimeoutError) as error:
        print(f'Cast connection ended: {error}', flush=True)
    finally:
        for task in connections:
            task.cancel()
        await asyncio.gather(*connections, return_exceptions=True)
        writer.close()
        if output:
            output.close()
        close_media()
        control_active = False
        advances = [count for _, count in checkpoints.values()]
        print(f'Media packets video={video} audio={audio} receiver_feedback={feedback} '
              f'checkpoint_advances={advances}', flush=True)

def close_media():
    global media
    if media:
        asyncio.get_running_loop().remove_reader(media)
        media.close()
        media = None

async def from_ipad_media(reader, writer):
    global media_client, video, audio
    if media_client:
        writer.close()
        return
    media_client = writer
    try:
        while True:
            length = struct.unpack('>H', await reader.readexactly(2))[0]
            if not 0 < length <= 1600:
                break
            packet = await reader.readexactly(length)
            if media is None:
                continue
            if len(packet) >= 19:
                if packet[1] & 127 == 96:
                    video += 1
                if packet[1] & 127 == 127:
                    audio += 1
            try:
                media.send(packet)
            except ConnectionRefusedError:
                pass
    except asyncio.IncompleteReadError:
        pass
    finally:
        media_client = None
        writer.close()

def from_tv_media():
    global feedback
    try:
        packet = media.recv(1536)
    except OSError:
        return
    if media_client:
        feedback += 1
        media_client.write(struct.pack('>H', len(packet)) + packet)
    offset = 0
    while offset + 4 <= len(packet):
        size = (struct.unpack_from('>H', packet, offset + 2)[0] + 1) * 4
        if offset + size > len(packet):
            break
        if (size >= 20 and packet[offset] == 0x8f and packet[offset + 1] == 206
                and packet[offset + 12:offset + 16] == b'CAST'):
            ssrc = struct.unpack_from('>I', packet, offset + 8)[0]
            checkpoint = packet[offset + 16]
            previous, count = checkpoints.get(ssrc, (255, 0))
            checkpoints[ssrc] = checkpoint, count + (checkpoint != previous)
        offset += size

async def main():
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    control = await asyncio.start_server(handle_cast, '127.0.0.1', 18009, ssl=context)
    data = await asyncio.start_server(from_ipad_media, '127.0.0.1', 18012)
    print('Orbit USB Cast relay ready on loopback', flush=True)
    async with control, data:
        await asyncio.gather(control.serve_forever(), data.serve_forever())

asyncio.run(main())
