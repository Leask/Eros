"""Serve local test media with HTTP byte-range support."""

from __future__ import annotations

import argparse
import os
import shutil
from collections.abc import Sequence
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class RangeRequestError(ValueError):
    """Raised when a Range header cannot be served."""


class RangeRequestHandler(SimpleHTTPRequestHandler):
    """SimpleHTTPRequestHandler variant suitable for AVPlayer test media."""

    range_start: int | None = None
    range_end: int | None = None

    def send_head(self):  # noqa: ANN201
        self.range_start = None
        self.range_end = None

        path = self.translate_path(self.path)
        if os.path.isdir(path):
            return super().send_head()

        try:
            file = open(path, 'rb')
        except OSError:
            self.send_error(HTTPStatus.NOT_FOUND, 'File not found')
            return None

        file_size = os.fstat(file.fileno()).st_size
        content_type = self.guess_type(path)
        try:
            byte_range = self.parse_range_header(file_size)
        except RangeRequestError:
            file.close()
            self.send_error(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
            return None

        if byte_range is None:
            self.send_response(HTTPStatus.OK)
            self.send_header('Content-type', content_type)
            self.send_header('Content-Length', str(file_size))
            self.send_header('Accept-Ranges', 'bytes')
            self.end_headers()
            return file

        start, end = byte_range
        self.range_start = start
        self.range_end = end
        file.seek(start)

        self.send_response(HTTPStatus.PARTIAL_CONTENT)
        self.send_header('Content-type', content_type)
        self.send_header('Content-Length', str(end - start + 1))
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Range', f'bytes {start}-{end}/{file_size}')
        self.end_headers()
        return file

    def parse_range_header(self, file_size: int) -> tuple[int, int] | None:
        header = self.headers.get('Range')
        if not header:
            return None
        if not header.startswith('bytes=') or ',' in header:
            raise RangeRequestError

        start_text, _, end_text = header[6:].partition('-')
        try:
            if start_text:
                start = int(start_text)
                end = int(end_text) if end_text else file_size - 1
            else:
                suffix_length = int(end_text)
                start = max(0, file_size - suffix_length)
                end = file_size - 1
        except ValueError:
            raise RangeRequestError

        if start < 0 or end < start or start >= file_size:
            raise RangeRequestError
        return start, min(end, file_size - 1)

    def copyfile(self, source, outputfile) -> None:  # noqa: ANN001
        if self.range_start is None or self.range_end is None:
            shutil.copyfileobj(source, outputfile)
            return

        remaining = self.range_end - self.range_start + 1
        while remaining > 0:
            chunk = source.read(min(1024 * 1024, remaining))
            if not chunk:
                break
            outputfile.write(chunk)
            remaining -= len(chunk)


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description='Serve Eros test media with HTTP byte-range support.'
    )
    parser.add_argument(
        '--directory',
        type=Path,
        default=Path.cwd(),
        help='Directory to serve. Default: current working directory.',
    )
    parser.add_argument(
        '--bind',
        default='0.0.0.0',
        help='Address to bind. Default: 0.0.0.0.',
    )
    parser.add_argument(
        '--port',
        type=int,
        default=8765,
        help='Port to listen on. Default: 8765.',
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    directory = args.directory.resolve()

    class Handler(RangeRequestHandler):
        def __init__(self, *handler_args, **handler_kwargs):  # noqa: ANN002, ANN003
            super().__init__(
                *handler_args,
                directory=str(directory),
                **handler_kwargs,
            )

    server = ThreadingHTTPServer((args.bind, args.port), Handler)
    print(f'Serving {directory} on http://{args.bind}:{args.port}/')
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
