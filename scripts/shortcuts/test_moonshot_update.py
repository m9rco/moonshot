"""Execute generated plist control flow offline. Third-party actions are stubs."""
import hashlib
import json
import plistlib
import re
import unittest

from moonshot_update import MOON, PREFIX, SIDE, VPN, generate


def sha(data):
    return hashlib.sha256(data if isinstance(data, bytes) else data.encode()).hexdigest()


class Run:
    def __init__(self, url, manifest, data, current=17):
        self.url, self.manifest, self.data = url, manifest, data
        self.current = current
        self.installed = 18
        self.wifi = "test-wifi"
        self.calls = []
        self.state = ""
        self.error = False
        self.messages = []

    def execute(self, workflow):
        outputs = {}
        skipping = None

        def value(param):
            if not isinstance(param, dict):
                return param
            if param.get("Type") == "Variable":
                return value(param["Variable"])
            entry = param["Value"]
            if param["WFSerializationType"] == "WFTextTokenAttachment":
                return outputs[entry["OutputUUID"]]
            string = entry["string"].encode("utf-16-le")
            for key, attachment in reversed(list(entry["attachmentsByRange"].items())):
                index = int(key[1:].split(",")[0])*2
                assert string[index:index+2] == "\ufffc".encode("utf-16-le")
                string = string[:index]+str(outputs[attachment["OutputUUID"]]).encode("utf-16-le")+string[index+2:]
            return string.decode("utf-16-le")

        questions = {q["ActionIndex"]: q["ParameterKey"] for q in workflow["WFWorkflowImportQuestions"]}
        for index, action in enumerate(workflow["WFWorkflowActions"]):
            params = action["WFWorkflowActionParameters"].copy()
            name = action["WFWorkflowActionIdentifier"].removeprefix(PREFIX)
            if skipping:
                if params.get("GroupingIdentifier") == skipping and params["WFControlFlowMode"] == 2:
                    skipping = None
                continue
            if index in questions:
                params[questions[index]] = self.url
            item = value(params.get("WFInput"))
            result = None
            if name == "conditional":
                code = params["WFCondition"]
                operand = value(params.get("WFNumberValue", params.get("WFConditionalActionString")))
                if not {101: lambda: not item, 1: lambda: item <= operand,
                        4: lambda: item == operand, 5: lambda: item != operand}[code]():
                    skipping = params["GroupingIdentifier"]
            elif name == "comment":
                pass
            elif name == "delay":
                assert params["WFDelayTime"] >= 3
            elif name == "exit":
                return
            elif name == "notification":
                self.messages.append(value(params["WFNotificationActionBody"]))
            elif name == "getwifi":
                result = self.wifi
            elif name == "gettext":
                result = value(params["WFTextActionText"])
            elif name == "downloadurl":
                url = value(params["WFURL"])
                assert params["WFHTTPMethod"] == "GET"
                if url == self.url:
                    self.calls.append("feed")
                    result = self.manifest
                else:
                    assert url == self.url.replace("/apps.json", "/Moonshot-0.2.4-18.ipa")
                    self.calls.append("ipa")
                    result = self.data
            elif name == "getvalueforkey":
                result = item.get(params["WFDictionaryKey"])
            elif name == "getitemfromlist":
                result = item[0]
            elif name == "number":
                result = int(value(params["WFNumberActionNumber"]))
            elif name == "text.match":
                result = re.fullmatch(params["WFMatchTextPattern"], value(params["text"]))
            elif name == "text.replace":
                result = item.replace(params["WFReplaceTextFind"], value(params["WFReplaceTextReplace"]))
            elif name == "hash":
                assert params["WFHashType"] == "SHA256"
                result = sha(item)
            elif name == "documentpicker.open":
                assert params["WFFileErrorIfNotFound"] is False
                result = self.state
            elif name == "documentpicker.save":
                assert params["WFAskWhereToSave"] is False and params["WFSaveFileOverwrite"]
                self.state = item
            elif name.startswith(MOON+"."):
                self.calls.append("widget")
                result = self.current
            elif name.startswith(VPN+"."):
                self.calls.append(params["operation"])
            elif name.startswith(SIDE+"."):
                assert value(params["ipaFile"]) == self.data
                self.calls.append("install")
                if self.error:
                    raise RuntimeError("installation interrupted")
                self.current = self.installed
            else:
                raise AssertionError(name)
            outputs[params["UUID"]] = result
        assert not skipping


class Tests(unittest.TestCase):
    def setUp(self):
        url = "https://example.invalid/sidestore/my-test-secret/apps.json"
        data = b"binary test fixture\0"
        self.version = dict(version="0.2.4", buildVersion="18", sha256=sha(data),
                            downloadURL=url.replace("apps.json", "Moonshot-0.2.4-18.ipa"))
        self.app = {"bundleIdentifier": MOON, "versions": [self.version]}
        self.runflow = Run(url, {"apps": [self.app]}, data)
        self.boot, self.update, self.cleanup = [
            plistlib.loads(plistlib.dumps(flow, fmt=plistlib.FMT_BINARY))
            for _, flow in generate("TEST123456", sha(url), sha(data))]

    def test_private_and_correct_team(self):
        for flow in [self.boot, self.update, self.cleanup]:
            self.assertNotIn("my-test-secret", json.dumps(flow))
            for action in flow["WFWorkflowActions"]:
                desc = action["WFWorkflowActionParameters"].get("AppIntentDescriptor")
                if desc:
                    self.assertEqual(action["WFWorkflowActionIdentifier"],
                                     desc["BundleIdentifier"]+"."+desc["AppIntentIdentifier"])
                    if desc["BundleIdentifier"] != VPN:
                        self.assertEqual(desc["TeamIdentifier"], "TEST123456")

    def test_bootstrap(self):
        self.runflow.execute(self.boot)
        self.assertEqual(self.runflow.calls, ["feed", "ipa", "enable", "install", "disable"])
        self.assertEqual(self.runflow.state, "idle")

    def test_current_or_newer(self):
        for current in (18, 19):
            self.runflow.current = current
            self.runflow.calls.clear()
            self.runflow.execute(self.update)
            self.assertEqual(self.runflow.calls, ["feed", "widget"])

    def test_update(self):
        self.runflow.execute(self.update)
        self.assertEqual(self.runflow.calls, ["feed", "widget", "ipa", "enable", "install", "disable", "widget"])
        self.assertIn("检查通过", self.runflow.messages[-1])

    def test_bad_install(self):
        self.runflow.installed = 17
        self.runflow.execute(self.update)
        self.assertIn("不匹配", self.runflow.messages[-1])
        self.assertEqual(self.runflow.calls[-2:], ["disable", "widget"])

    def test_invalid_version_or_origin(self):
        for field, wrong in (("version", "../else"), ("buildVersion", "0"), ("buildVersion", "99.1"),
                             ("downloadURL", "https://example.com/other.ipa"), ("sha256", "no")):
            old = self.version[field]
            self.version[field] = wrong
            self.runflow.execute(self.update)
            self.version[field] = old
        self.app["bundleIdentifier"] = "other"
        self.runflow.execute(self.update)
        self.assertNotIn("ipa", self.runflow.calls)
        self.assertNotIn("enable", self.runflow.calls)

    def test_no_wifi_or_wrong_source(self):
        self.runflow.wifi = ""
        self.runflow.execute(self.update)
        self.runflow.wifi = "test-wifi"
        self.runflow.url += "?wrong"
        self.runflow.execute(self.update)
        self.assertFalse(self.runflow.calls)

    def test_tamper(self):
        self.runflow.data += b"tampered"
        self.runflow.execute(self.update)
        self.assertNotIn("enable", self.runflow.calls)
        self.version["sha256"] = sha(self.runflow.data)
        self.runflow.calls.clear()
        self.runflow.execute(self.boot)
        self.assertEqual(self.runflow.calls, ["feed"])

    def test_stale_vpn_and_recovery(self):
        self.runflow.execute(self.cleanup)
        self.assertFalse(self.runflow.calls)
        self.runflow.error = True
        with self.assertRaises(RuntimeError):
            self.runflow.execute(self.update)
        self.assertEqual(self.runflow.state, "pending")
        self.runflow.execute(self.update)
        self.assertEqual(self.runflow.calls.count("enable"), 1)
        self.runflow.execute(self.cleanup)
        self.runflow.execute(self.cleanup)
        self.assertEqual(self.runflow.calls.count("disable"), 1)
        self.assertEqual(self.runflow.state, "idle")


if __name__ == "__main__":
    unittest.main()
