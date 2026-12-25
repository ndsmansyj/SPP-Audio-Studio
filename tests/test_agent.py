import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "worker"))
import spp_worker as w


class AgentTests(unittest.TestCase):
    def test_capabilities(self):
        with patch.object(w, "doctor_report", return_value={"checks": {"format_converter_binary": True}}):
            c = w.capabilities()["commands"]
        self.assertTrue(c["convert"]["ready"])
        self.assertFalse(c["separate"]["ready"])
        self.assertIn("mel_runtime", c["separate"]["missing"])
        self.assertEqual(c["separate"]["parameters"]["--keep"]["choices"], ["instrumental", "vocals", "both"])
        self.assertTrue(c["clone"]["parameters"]["--text"]["required"])
        self.assertTrue(c["voice-delete"]["writes"])
        self.assertFalse(c["settings"]["writes"])

    def test_preferences(self):
        prefs = {"separate.outputMode":"custom", "separate.outputDir":"/tmp/输出 A",
                 "separate.keep":"vocals", "clone.outputMode":"reference", "token":"SECRET"}
        with patch.object(w, "studio_preferences", return_value=prefs), \
             patch.object(w, "load_settings", return_value={"default_voice":"id","password":"SECRET"}), \
             patch.object(w, "model_report", return_value={"ok": True, "download_source":"mirror"}):
            data = w.agent_settings()
            self.assertNotIn("SECRET", json.dumps(data))
            self.assertEqual(data["default_voice"], "id")
            self.assertEqual(data["download_source"], "mirror")
            for cmd, dest in [(["separate","/test/a.wav"],"/tmp/输出 A"),
                              (["clone","--ref-audio","/test/a.wav","--text","a"],"/test"),
                              (["convert","/test/a.ncm"],"/test"),
                              (["separate","/test/a.wav","--output-dir","/override","--keep","both"],"/override")]:
                a = w.build_parser().parse_args(cmd)
                w.use_preferences(a)
                self.assertEqual(a.output_dir,dest)
                if cmd[0] == "separate":
                    self.assertEqual(a.keep,"both" if "--keep" in cmd else "vocals")

    def test_missing_custom_directory(self):
        with patch.object(w, "studio_preferences", return_value={"convert.outputMode":"custom"}):
            with self.assertRaises(ValueError):
                w.use_preferences(w.build_parser().parse_args(["convert","/tmp/a.ncm"]))


if __name__ == "__main__":
    unittest.main()
