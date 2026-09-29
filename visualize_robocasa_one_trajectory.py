#!/usr/bin/env python3
"""Save RoboCasa dataset playback or VJEPA evaluation videos.

This script wraps `robocasa.scripts.playback_dataset` for expert trajectories
and `evals.main` for VJEPA planner evaluations.

Examples:
    python visualize_robocasa_one_trajectory.py --n 1 --video-path /tmp/robocasa_demo.mp4
    python visualize_robocasa_one_trajectory.py --n 1 --use-obs --video-path /tmp/robocasa_obs.mp4
    python visualize_robocasa_one_trajectory.py --n 5
    python visualize_robocasa_one_trajectory.py --agent vjepa --eval-config configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2.yaml --n 5
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent
ROBOCASA_ROOT = ROOT / "robocasa"
JEPAWM_ROOT = ROOT / "jepa-wms"
DATASET_DEFAULT = ROOT / "datasets" / "robocasa" / "combine_all_im256.hdf5"
PLAYBACK_SCRIPT = ROBOCASA_ROOT / "robocasa" / "scripts" / "playback_dataset.py"


def build_py_path() -> str:
    entries = [
        str(ROBOCASA_ROOT),
        str(ROBOCASA_ROOT / "robocasa"),
    ]
    existing = os.environ.get("PYTHONPATH")
    if existing:
        entries.append(existing)
    return ":".join(entries)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Save RoboCasa playback or VJEPA evaluation videos."
    )
    parser.add_argument(
        "--agent",
        choices=("expert", "vjepa"),
        default="expert",
        help="Replay expert dataset trajectories or run the VJEPA planner (default: expert).",
    )
    parser.add_argument(
        "--eval-config",
        type=str,
        help="VJEPA evaluation YAML, relative to jepa-wms/ or the workspace root.",
    )
    parser.add_argument(
        "--device",
        default="cuda:0",
        help="Device for VJEPA evaluation (default: cuda:0).",
    )
    parser.add_argument(
        "--checkpoint",
        type=str,
        default=str(ROOT / "jepa_wm_droid.pth.tar"),
        help="VJEPA checkpoint path or URL (default: jepa_wm_droid.pth.tar in workspace root).",
    )
    parser.add_argument(
        "--dataset",
        type=str,
        default=str(DATASET_DEFAULT),
        help="Path to the RoboCasa HDF5 dataset (default: datasets/robocasa/combine_all_im256.hdf5)",
    )
    parser.add_argument(
        "--n",
        type=int,
        default=1,
        help="Number of trajectories to play back (default: 1)",
    )
    parser.add_argument(
        "--render-camera",
        type=str,
        default="robot0_leftview",
        help="Camera name to use for the saved video.",
    )
    parser.add_argument(
        "--video-path",
        type=str,
        default=None,
        help="Expert playback output path; VJEPA rollout videos go to the eval config's run directory.",
    )
    parser.add_argument(
        "--video-skip",
        type=int,
        default=1,
        help="Write one video frame every N env steps.",
    )
    parser.add_argument(
        "--playback-fps",
        type=float,
        default=20,
        help="Maximum playback rate for expert dataset videos.",
    )
    parser.add_argument(
        "--camera-height",
        type=int,
        default=512,
        help="Offscreen render image height.",
    )
    parser.add_argument(
        "--camera-width",
        type=int,
        default=512,
        help="Offscreen render image width.",
    )
    parser.add_argument(
        "--use-obs",
        action="store_true",
        help="Replay the saved RGB observations instead of using the simulator to render.",
    )
    parser.add_argument(
        "--first",
        action="store_true",
        help="Only render the first frame of the episode.",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Print extra debug information.",
    )
    parser.add_argument(
        "--filter-key",
        type=str,
        default=None,
        help="Optional trajectory filter key in the dataset file.",
    )
    parser.add_argument(
        "--use-actions",
        action="store_true",
        help="Play back the logged actions instead of reloading sim states.",
    )
    parser.add_argument(
        "--use-abs-actions",
        action="store_true",
        help="Play back absolute actions instead of sim states.",
    )

    args = parser.parse_args()

    if args.playback_fps <= 0:
        parser.error("--playback-fps must be greater than zero")

    if args.agent == "vjepa":
        if not args.eval_config:
            parser.error("--agent vjepa requires --eval-config")
        if args.use_obs or args.first or args.use_actions or args.use_abs_actions or args.filter_key:
            parser.error("dataset playback options cannot be used with --agent vjepa")
        if args.video_path:
            parser.error("--video-path is for expert playback; VJEPA videos use the eval config's output folder")

        config_path = Path(args.eval_config).expanduser()
        if not config_path.is_absolute():
            candidates = (ROOT / config_path, JEPAWM_ROOT / config_path)
            config_path = next((candidate for candidate in candidates if candidate.exists()), candidates[-1])
        if not config_path.is_file():
            parser.error(f"VJEPA eval config not found: {config_path}")

        cmd = [
            sys.executable,
            "-m",
            "evals.main",
            "--fname",
            str(config_path),
            "--debug",
            "--devices",
            args.device,
            "--eval-episodes",
            str(args.n),
        ]
        if args.checkpoint:
            checkpoint = args.checkpoint
            if not checkpoint.startswith(("http://", "https://")):
                checkpoint_path = Path(checkpoint).expanduser()
                if not checkpoint_path.is_absolute():
                    candidates = (ROOT / checkpoint_path, JEPAWM_ROOT / checkpoint_path)
                    checkpoint_path = next(
                        (candidate for candidate in candidates if candidate.is_file()), candidates[0]
                    )
                if not checkpoint_path.is_file():
                    parser.error(f"VJEPA checkpoint not found: {checkpoint_path}")
                checkpoint = str(checkpoint_path)
            cmd.extend(["--checkpoint", checkpoint])
        print("Launching VJEPA planner evaluation...")
        print("Rollout videos and logs will be written under the eval config's output folder.")
        print("Command:")
        print(" ".join(cmd))
        print()
        result = subprocess.run(cmd, env=os.environ.copy(), cwd=JEPAWM_ROOT, check=False)
        if result.returncode != 0:
            if result.returncode < 0:
                reason = f"signal {-result.returncode}"
            else:
                reason = f"exit code {result.returncode}"
            raise SystemExit(f"VJEPA evaluator terminated with {reason}")
        return

    if not PLAYBACK_SCRIPT.exists():
        raise FileNotFoundError(
            f"RoboCasa playback script not found at {PLAYBACK_SCRIPT}. "
            "Make sure the robocasa repo is checked out under the workspace root."
        )

    env = os.environ.copy()
    env["PYTHONPATH"] = build_py_path()

    cmd = [
        sys.executable,
        str(PLAYBACK_SCRIPT),
        "--dataset",
        args.dataset,
        "--n",
        str(args.n),
        "--video_skip",
        str(args.video_skip),
        "--camera_height",
        str(args.camera_height),
        "--camera_width",
        str(args.camera_width),
        "--playback_fps",
        str(args.playback_fps),
    ]

    cmd.extend(["--video_path", args.video_path or str(ROOT / "robocasa_single_traj.mp4")])

    cmd.extend(["--render_image_names", args.render_camera])
    if args.use_obs:
        cmd.append("--use-obs")
    if args.first:
        cmd.append("--first")
    if args.verbose:
        cmd.append("--verbose")
    if args.filter_key:
        cmd.extend(["--filter_key", args.filter_key])
    if args.use_actions:
        cmd.append("--use-actions")
    if args.use_abs_actions:
        cmd.append("--use-abs-actions")

    print("Launching RoboCasa trajectory playback...")
    print("Command:")
    print(" ".join(cmd))
    print()

    subprocess.run(cmd, env=env, check=False)


if __name__ == "__main__":
    main()
