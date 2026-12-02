"""The renderer of the walkthrough: it writes the recorded session into the composition, and
renders the composition with HyperFrames.

`render(session, out_dir)` writes <out_dir>/walkthrough.mp4, 1920 by 1080 at 30 frames a second,
and each GIF of `GIFS` at 960 by 540, which FFmpeg cuts from the MP4. HyperFrames renders a video
of about 22 MiB, and FFmpeg encodes it again at `MP4_CRF`, about 6 MiB, so docs/media can hold it
beside the GIFs that the repository's README shows. `snapshot(session, out_dir, seconds)` writes a PNG of each second named, to look
at a frame before a whole render. HyperFrames runs with its telemetry off and installs no skill.
"""

import json
import os
import pathlib
import shutil
import subprocess
import tempfile

import chapters

HERE = pathlib.Path(__file__).resolve().parent
COMPOSITION = HERE / "composition"
# Each script of the composition, in the order the page runs them.
SCRIPTS = [
    "motion.js",
    "terminal.js",
    "charts.js",
    "scenes_story.js",
    "scenes_stall.js",
    "scenes_features.js",
    "scenes_busy.js",
    "scenes_grpc.js",
    "scenes_answer.js",
    "main.js",
]
HYPERFRAMES = "hyperframes@0.10.7"
FPS = 30
# Each GIF: its file, and its parts in order. A part is a chapter's id, or a chapter's id with the
# seconds into it where the part starts and ends. Then the width and the frames a second of each.
# The README opens on `stall.gif`: the p99 of one run from the plan and from the send, then the
# two curves of its percentiles.
GIFS = {
    "stall.gif": [("stall", 7.6, 11.5), ("stall", 25.0, 31.5)],
    "plan.gif": ["title", "plan"],
    "first-run.gif": ["first"],
    "limit.gif": ["limit"],
    "grpc.gif": ["grpc"],
}
GIF_WIDTH = 960
# The quality at which FFmpeg encodes the MP4 again: frames of still text need few bytes.
MP4_CRF = 30
GIF_FPS = 12
RENDER_WAIT_S = 3600


def json_in_html(value):
    """JSON that a <script> element holds: a `</` would end the element, so it is escaped."""
    return json.dumps(value, ensure_ascii=False).replace("</", "<\\/")


def page(session):
    """The composition's page with the session in it, and the video's length in seconds."""
    timed, length = chapters.timed()
    film = {"chapters": timed, "duration": length, "fade": chapters.FADE_S}
    scripts = "\n".join((COMPOSITION / name).read_text() for name in SCRIPTS)
    html = (COMPOSITION / "index.html").read_text()
    for marker, value in (
        ("/* STYLE */", (COMPOSITION / "style.css").read_text()),
        ("/* SCRIPTS */", scripts),
        ("__SESSION__", json_in_html(session)),
        ("__CHAPTERS__", json_in_html(film)),
        ("__DURATION__", str(length)),
    ):
        if marker not in html:
            raise SystemExit(f"walkthrough: composition/index.html has no {marker}")
        html = html.replace(marker, value)
    return html, length


def environment():
    return dict(os.environ, HYPERFRAMES_NO_TELEMETRY="1", DO_NOT_TRACK="1", HYPERFRAMES_SKIP_SKILLS="1")


def hyperframes(*arguments):
    subprocess.run(["npx", "-y", HYPERFRAMES, *arguments], env=environment(), check=True, timeout=RENDER_WAIT_S)


def project(scratch, session):
    """A HyperFrames project in `scratch` whose page is the composition, and the video's length."""
    directory = pathlib.Path(scratch) / "walkthrough"
    subprocess.run(
        ["npx", "-y", HYPERFRAMES, "init", str(directory), "--example", "blank", "--non-interactive", "--skip-skills"],
        env=environment(),
        check=True,
        capture_output=True,
        timeout=RENDER_WAIT_S,
    )
    html, length = page(session)
    (directory / "index.html").write_text(html)
    return directory, length


def spans(parts):
    """The seconds of the video where each part starts and ends."""
    timed, _ = chapters.timed()
    starts = {chapter["id"]: (chapter["start"], chapter["duration"]) for chapter in timed}
    for part in parts:
        name, into, out = part if isinstance(part, tuple) else (part, 0.0, None)
        start, duration = starts[name]
        yield start + into, start + (duration if out is None else out)


def gif(video, output, parts):
    """The GIF of `parts`, cut from the MP4 and joined, with one palette for all its frames."""
    cuts = list(spans(parts))
    trims = "".join(f"[0:v]trim=start={start}:end={end},setpts=PTS-STARTPTS[s{index}];" for index, (start, end) in enumerate(cuts))
    joined = "".join(f"[s{index}]" for index in range(len(cuts))) + f"concat=n={len(cuts)}:v=1:a=0[joined];"
    scale = f"[joined]fps={GIF_FPS},scale={GIF_WIDTH}:-1:flags=lanczos,split[a][b];"
    palette = "[a]palettegen=max_colors=256:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-i", str(video), "-filter_complex", trims + joined + scale + palette, "-loop", "0", str(output)],
        check=True,
    )  # fmt: skip


def render(session, out_dir, gif_too=True):
    """Renders the session into <out_dir>/walkthrough.mp4, and the GIF beside it."""
    out_dir.mkdir(parents=True, exist_ok=True)
    video = out_dir / "walkthrough.mp4"
    with tempfile.TemporaryDirectory() as scratch:
        directory, length = project(scratch, session)
        rendered = pathlib.Path(scratch) / "rendered.mp4"
        hyperframes("render", str(directory), "--format", "mp4", "--fps", str(FPS), "--quality", "delivery", "--quiet", "-o", str(rendered))
        compact(rendered, video)
        print(f"walkthrough: {video}: {length} s, {video.stat().st_size // 1024} KiB")
        # From the render before the second encoding, whose frames a GIF's palette holds in fewer
        # bytes.
        if gif_too:
            gifs(rendered, out_dir)


def compact(rendered, video):
    """Encodes `rendered` again into `video`, with its index first, so a browser plays it as it loads."""
    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-y", "-i", str(rendered), "-c:v", "libx264", "-preset", "slow",
            "-crf", str(MP4_CRF), "-tune", "stillimage", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-an", str(video),
        ],
        check=True,
    )  # fmt: skip


def gifs(video, out_dir):
    """Cuts each GIF of `GIFS` from `video` into `out_dir`."""
    for name, held in GIFS.items():
        output = out_dir / name
        gif(video, output, held)
        print(f"walkthrough: {output}: {output.stat().st_size // 1024} KiB")


def snapshot(session, out_dir, seconds):
    """Writes a PNG of the frame at each of `seconds` into `out_dir`."""
    out_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as scratch:
        directory, _ = project(scratch, session)
        stills = pathlib.Path(scratch) / "stills"
        hyperframes("snapshot", str(directory), "--at", ",".join(str(second) for second in seconds), "--no-end", "-o", str(stills))
        for still in sorted(stills.glob("*.png")):
            shutil.copy(still, out_dir / still.name)
