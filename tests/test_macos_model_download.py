"""Regression tests for Qwen model download recovery without multi-GB traffic."""
import hashlib
import importlib.util
import io
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

WORKER_PATH = Path(__file__).resolve().parents[1] / "worker" / "spp_worker.py"
spec = importlib.util.spec_from_file_location("spp_worker_macos_test", WORKER_PATH)
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)

GOOD = b"safetensors-fixture-good"
SHA = hashlib.sha256(GOOD).hexdigest()


class DownloadRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.target = Path(self.tmp.name) / "model.safetensors"
        self.source = "https://modelscope.cn"
        self.part = self.target.with_suffix(".safetensors.part.https-modelscope-cn")

    def download(self, source_calls):
        calls = []

        def mock_run(cmd):
            self.assertEqual(cmd[0], "/usr/bin/curl")
            resumed = "-C" in cmd
            filename = Path(cmd[cmd.index("-o") + 1])
            result, payload = source_calls.pop(0)
            calls.append((resumed, cmd[-1], filename))
            with open(filename, "ab" if resumed else "wb") as f:
                f.write(payload)
            return SimpleNamespace(returncode=result)

        with patch.object(worker.subprocess, "run", side_effect=mock_run), redirect_stdout(io.StringIO()):
            worker._download_one("test/repo", "pinned", "model.safetensors", len(GOOD),
                                 SHA, self.target, "auto", endpoint_order=[self.source])
        return calls

    def test_oversize_partial_resets_before_curl(self):
        self.part.write_bytes(GOOD + b"x" * 10)
        calls = self.download([(0, GOOD)])
        self.assertEqual([c[0] for c in calls], [False])
        self.assertEqual(self.target.read_bytes(), GOOD)
        self.assertFalse(self.part.exists())

    def test_complete_partial_with_valid_hash_promoted_without_network(self):
        self.part.write_bytes(GOOD)
        calls = self.download([])
        self.assertEqual(calls, [])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_complete_partial_with_invalid_hash_restarts(self):
        self.part.write_bytes(b"x" * len(GOOD))
        calls = self.download([(0, GOOD)])
        self.assertEqual([c[0] for c in calls], [False])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_resume_hash_mismatch_retries_from_zero(self):
        self.part.write_bytes(b"BAD")
        calls = self.download([(0, b"x" * (len(GOOD) - 3)), (0, GOOD)])
        self.assertEqual([c[0] for c in calls], [True, False])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_valid_target_skips_network(self):
        self.target.write_bytes(GOOD)
        calls = self.download([])
        self.assertEqual(calls, [])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_invalid_new_result_uses_alternative_source(self):
        calls = []
        def fake_run(cmd):
            endpoint = cmd[-1]
            part = Path(cmd[cmd.index("-o") + 1])
            calls.append(endpoint)
            part.write_bytes(GOOD + b"bad" if "modelscope" in endpoint else GOOD)
            return SimpleNamespace(returncode=0)
        with patch.object(worker.subprocess, "run", side_effect=fake_run), redirect_stdout(io.StringIO()):
            worker._download_one("test/repo", "pinned", "model.safetensors", len(GOOD),
                                 SHA, self.target, "auto",
                                 endpoint_order=[worker.MODELSCOPE_ENDPOINT, worker.HF_OFFICIAL])
        self.assertEqual(len(calls), 2)
        self.assertIn("huggingface.co", calls[-1])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_network_failure_keeps_smaller_part(self):
        def fake_run(cmd):
            Path(cmd[cmd.index("-o") + 1]).write_bytes(b"PART")
            return SimpleNamespace(returncode=28)
        with patch.object(worker.subprocess, "run", side_effect=fake_run), redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, "curl=28"):
                worker._download_one("test/repo", "pinned", "model.safetensors", len(GOOD),
                                     SHA, self.target, "auto", endpoint_order=[self.source])
        self.assertEqual(self.part.read_bytes(), b"PART")

    def test_bad_full_target_is_not_deleted_until_valid_replacement(self):
        self.target.write_bytes(b"x" * len(GOOD))
        self.download([(0, GOOD)])
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_qwen_sources_allow_explicit_official_and_mirror(self):
        self.assertEqual(worker._model_endpoint_order("qwen", "official")[0], worker.HF_OFFICIAL)
        self.assertEqual(worker._model_endpoint_order("qwen", "mirror")[0], worker.HF_MIRROR)
        self.assertEqual(worker._model_endpoint_order("qwen", "auto")[0], worker.MODELSCOPE_ENDPOINT)
        self.assertEqual(len(worker._model_endpoint_order("qwen", "auto")), 3)

    def test_whisper_sources_prefer_modelscope_in_auto_and_respect_overrides(self):
        self.assertEqual(worker._model_endpoint_order("whisper", "auto")[0], worker.MODELSCOPE_ENDPOINT)
        self.assertEqual(len(worker._model_endpoint_order("whisper", "auto")), 3)
        self.assertEqual(worker._model_endpoint_order("whisper", "official")[0], worker.HF_OFFICIAL)
        self.assertEqual(worker._model_endpoint_order("whisper", "mirror")[0], worker.HF_MIRROR)

    def test_whisper_model_complete_accepts_q4_and_legacy_fp16(self):
        q4_dir = Path(self.tmp.name) / "q4"
        q4_dir.mkdir()
        self.assertFalse(worker._whisper_model_complete(q4_dir, verify_hashes=False))
        (q4_dir / "config.json").write_bytes(b"x" * worker.WHISPER_FILES["config.json"])
        (q4_dir / "weights.npz").write_bytes(b"x" * worker.WHISPER_FILES["weights.npz"])
        self.assertTrue(worker._whisper_model_complete(q4_dir, verify_hashes=False))

        legacy_dir = Path(self.tmp.name) / "legacy"
        legacy_dir.mkdir()
        (legacy_dir / "config.json").write_bytes(b"x" * worker.LEGACY_WHISPER_FILES["config.json"])
        with open(legacy_dir / "weights.safetensors", "wb") as f:
            f.truncate(worker.LEGACY_WHISPER_FILES["weights.safetensors"])
        self.assertTrue(worker._whisper_model_complete(legacy_dir, verify_hashes=False))

        incomplete_dir = Path(self.tmp.name) / "incomplete"
        incomplete_dir.mkdir()
        (incomplete_dir / "config.json").write_bytes(b"x" * worker.WHISPER_FILES["config.json"])
        self.assertFalse(worker._whisper_model_complete(incomplete_dir, verify_hashes=False))

    def test_whisper_model_complete_rejects_mixed_q4_and_stray_safetensors(self):
        mixed_dir = Path(self.tmp.name) / "mixed"
        mixed_dir.mkdir()
        (mixed_dir / "config.json").write_bytes(b"x" * worker.WHISPER_FILES["config.json"])
        (mixed_dir / "weights.npz").write_bytes(b"x" * worker.WHISPER_FILES["weights.npz"])
        (mixed_dir / "weights.safetensors").write_bytes(b"")
        self.assertFalse(worker._whisper_model_complete(mixed_dir, verify_hashes=False))

    def test_resolve_environment_keeps_working_legacy_when_q4_dir_is_empty(self):
        root = Path(self.tmp.name) / "env"
        data_dir = root / "data"
        model_dir = data_dir / "Models"
        cache_dir = root / "cache"
        voice_dir = data_dir / "Voices"
        runtime_dir = data_dir / "Runtime"
        legacy_dir = model_dir / "whisper-turbo"
        q4_dir = model_dir / "whisper-turbo-q4"
        legacy_dir.mkdir(parents=True)
        q4_dir.mkdir(parents=True)
        (legacy_dir / "config.json").write_bytes(b"x" * worker.LEGACY_WHISPER_FILES["config.json"])
        with open(legacy_dir / "weights.safetensors", "wb") as f:
            f.truncate(worker.LEGACY_WHISPER_FILES["weights.safetensors"])

        with patch.multiple(
            worker,
            DATA_DIR=data_dir,
            CACHE_DIR=cache_dir,
            VOICE_DIR=voice_dir,
            MODEL_DIR=model_dir,
            RUNTIME_DIR=runtime_dir,
            SETTINGS_FILE=data_dir / "settings.json",
        ):
            env = worker.resolve_environment()
            self.assertEqual(env["asr_model"], legacy_dir)
            self.assertEqual(env["asr_model_source"], "managed")

            (q4_dir / "config.json").write_bytes(b"x" * worker.WHISPER_FILES["config.json"])
            with open(q4_dir / "weights.npz", "wb") as f:
                f.truncate(worker.WHISPER_FILES["weights.npz"])
            env_after = worker.resolve_environment()
            self.assertEqual(env_after["asr_model"], q4_dir)
            self.assertEqual(env_after["asr_model_source"], "managed")

    def test_clone_failure_masks_text_before_truncation(self):
        base = Path(self.tmp.name)
        cfg = dict(qwen_model=base, qwen_runtime_installed=True, qwen_python=base/'python',
                   asr_python='', asr_model='', asr_python_source='linked', qwen_python_source='linked')
        text = '秘密文案' * 800
        ref = '私有模板原话'
        proc = SimpleNamespace(returncode=1, stderr='Permission denied', stdout=text + ref)
        with patch.object(worker, 'resolve_environment', return_value=cfg), patch.object(worker, 'run_capture', return_value=proc):
            with self.assertRaises(RuntimeError) as error:
                worker.bridge_clone(base/'ref.wav', text, ref, base, .9, 1, 50, 1.05)
        self.assertNotIn('秘密文案', str(error.exception))
        self.assertNotIn(ref, str(error.exception))
        self.assertIn('Permission denied', str(error.exception))

    def test_qwen_bridge_transcribe_parses_marker_and_handles_empty_and_timeout(self):
        import subprocess
        bridge_path = Path(__file__).resolve().parents[1] / "worker" / "qwen_bridge.py"
        bridge_spec = importlib.util.spec_from_file_location("qwen_bridge_macos_test", bridge_path)
        bridge = importlib.util.module_from_spec(bridge_spec)
        bridge_spec.loader.exec_module(bridge)

        fake_py = Path(self.tmp.name) / "python"
        fake_py.write_text("", encoding="utf-8")
        fake_model = Path(self.tmp.name) / "asr_model"
        fake_model.mkdir()
        wav = Path(self.tmp.name) / "ref.wav"
        wav.write_bytes(b"RIFF")

        with patch.multiple(bridge, ASR_PY=fake_py, ASR_MODEL=fake_model):
            with patch.object(
                bridge.subprocess,
                "run",
                return_value=SimpleNamespace(
                    returncode=0,
                    stdout='Downloading log...\nASR_JSON={"text": " 你好世界 "}\n',
                    stderr="",
                ),
            ):
                self.assertEqual(bridge.transcribe(wav), "你好世界")

            with patch.object(
                bridge.subprocess,
                "run",
                return_value=SimpleNamespace(
                    returncode=0,
                    stdout='ASR_JSON={"text": "   "}\n',
                    stderr="",
                ),
            ):
                with self.assertRaisesRegex(RuntimeError, "未识别到有效语音"):
                    bridge.transcribe(wav)

            with patch.object(
                bridge.subprocess,
                "run",
                side_effect=subprocess.TimeoutExpired(cmd=["python"], timeout=300),
            ):
                with self.assertRaisesRegex(RuntimeError, "超时"):
                    bridge.transcribe(wav)

    def test_prepare_separator_input_handles_direct_ncm_and_containers(self):
        root = Path(self.tmp.name) / "sep"
        root.mkdir()
        tmp = root / "tmp"
        tmp.mkdir()

        for ext in (".wav", ".mp3", ".flac"):
            p = root / f"song{ext}"
            p.write_bytes(b"audio")
            self.assertEqual(worker.prepare_separator_input(p, tmp), p)

        ncm = root / "track.ncm"
        ncm.write_bytes(b"CTENFDAM")
        fake_bin = root / "format_converter"
        fake_bin.write_bytes(b"bin")

        def fake_ncm_capture(cmd, env=None):
            out_dir = Path(cmd[cmd.index("--out") + 1])
            produced = out_dir / "track.flac"
            produced.write_bytes(b"fLaC")
            return SimpleNamespace(returncode=0, stdout="ok", stderr="")

        with patch.object(worker, "FORMAT_BIN", fake_bin), \
             patch.object(worker, "run_capture", side_effect=fake_ncm_capture):
            converted = worker.prepare_separator_input(ncm, tmp)
            self.assertEqual(converted.name, "track.flac")
            self.assertTrue(converted.is_file())

        mp4 = root / "clip.mp4"
        mp4.write_bytes(b"mp4data")
        fake_ffmpeg = root / "ffmpeg"
        fake_ffmpeg.write_bytes(b"ffmpeg")

        def fake_ffmpeg_capture(cmd, env=None):
            wav_out = Path(cmd[-1])
            wav_out.write_bytes(b"RIFF" + b"\x00" * 60)
            return SimpleNamespace(returncode=0, stdout="", stderr="")

        with patch.object(worker, "locate_ffmpeg", return_value=fake_ffmpeg), \
             patch.object(worker, "run_capture", side_effect=fake_ffmpeg_capture):
            wav = worker.prepare_separator_input(mp4, tmp)
            self.assertEqual(wav.name, "separator-input.wav")
            self.assertTrue(wav.is_file())


if __name__ == "__main__":
    unittest.main()
