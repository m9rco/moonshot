#!/usr/bin/env python3
"""Generate personal iPhone workflows. Never sign the private feed URL."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from urllib.parse import urlsplit
import uuid
import zipfile

MOON = "dev.moonshot.mobile"
SIDE = "com.SideStore.SideStore"
VPN = "com.jkcoxson.LocalDevVPN"
VPN_TEAM = "42Q7QX86GV"
PREFIX = "is.workflow.actions."
NAMES = {"bootstrap": "Moonshot 首次升级 18", "update": "Moonshot 自动更新",
         "cleanup": "Moonshot 断开更新隧道"}


def uid():
    return str(uuid.uuid4()).upper()


def ref(output):
    return {"WFSerializationType": "WFTextTokenAttachment", "Value": output}


def text(*parts):
    """Shortcuts addresses variable placeholders in UTF-16 code units."""
    string = ""
    variables = {}
    for part in parts:
        if isinstance(part, str):
            string += part
        else:
            offset = len(string.encode("utf-16-le")) // 2
            variables["{%d, 1}" % offset] = part
            string += "\ufffc"
    if not variables:
        return string
    return {"WFSerializationType": "WFTextTokenString",
            "Value": {"string": string, "attachmentsByRange": variables}}


class Workflow:
    def __init__(self, team, source_hash, legacy=False):
        self.team = team
        self.source_hash = source_hash
        self.legacy = legacy
        self.actions = []
        self.questions = []
        self.marker = "Moonshot-VPN-" + source_hash[:10] + ".txt"

    def add(self, action, name="", **args):
        key = uid()
        parameters = {"UUID": key, **args}
        if name:
            parameters["CustomOutputName"] = name
        self.actions.append({"WFWorkflowActionIdentifier": action,
                             "WFWorkflowActionParameters": parameters})
        return {"Type": "ActionOutput", "OutputUUID": key, "OutputName": name}

    def builtin(self, action, name="", **args):
        return self.add(PREFIX + action, name, **args)

    def intent(self, app, bundle, team, action, name="", **args):
        return self.add(bundle + "." + action, name, ShowWhenRun=False,
                        AppIntentDescriptor={"BundleIdentifier": bundle, "TeamIdentifier": team,
                                             "AppIntentIdentifier": action, "Name": app}, **args)

    def vpn(self, connect):
        if self.legacy:
            self.intent("LocalDevVPN", VPN, VPN_TEAM,
                        ("Start" if connect else "Stop") + "LocalDevVPNIntent")
        else:
            self.intent("LocalDevVPN", VPN, VPN_TEAM, "ControlLocalDevVPNIntent",
                        operation="enable" if connect else "disable", intermediateAddressPolicy="appSetting")

    def check(self, name):
        reported = self.intent("Moonshot", MOON + "." + self.team, self.team, "MoonshotBuildIntent", name)
        self.stop_if(reported, 101, "无法读取 Moonshot 构建号。")
        return self.builtin("number", name + "号", WFNumberActionNumber=ref(reported))

    def notify(self, message):
        self.builtin("notification", WFNotificationActionTitle="Moonshot",
                     WFNotificationActionBody=message, WFNotificationActionSound=False)

    def stop_if(self, subject, condition, message=None, **value):
        group = uid()
        self.builtin("conditional", GroupingIdentifier=group, WFControlFlowMode=0,
                     WFInput={"Type": "Variable", "Variable": ref(subject)},
                     WFCondition=condition, **value)
        if message:
            self.notify(message)
        self.builtin("exit")
        self.builtin("conditional", GroupingIdentifier=group, WFControlFlowMode=2)

    def require(self, subject, expected, reason):
        # Dictionary values have type Any. Shortcuts drops the right operand
        # of a string comparison unless the left operand is explicitly text.
        string = self.builtin("gettext", "待验证文本", WFTextActionText=text(subject))
        self.stop_if(string, 101, reason)
        self.stop_if(string, 5, reason, WFConditionalActionString=text(expected))

    def digest(self, item, name):
        return self.builtin("hash", name, WFHashType="SHA256", WFInput=ref(item))

    def field(self, item, key):
        return self.builtin("getvalueforkey", key, WFInput=ref(item),
                            WFDictionaryKey=key, WFGetDictionaryValueType="Value")

    def first(self, item, name):
        return self.builtin("getitemfromlist", name, WFInput=ref(item), WFItemSpecifier="First Item")

    def read_state(self):
        file = self.builtin("documentpicker.open", "更新标记", WFGetFilePath=self.marker,
                            WFFileErrorIfNotFound=False, WFGetFolderContents=False)
        return self.builtin("gettext", "更新状态", WFTextActionText=text(file))

    def write_state(self, state):
        note = self.builtin("gettext", WFTextActionText=state)
        self.builtin("documentpicker.save", WFInput=ref(note), WFAskWhereToSave=False,
                     WFSaveFileOverwrite=True, WFFileDestinationPath=self.marker)

    def cleanup(self):
        self.builtin("comment", WFCommentActionText="仅清理 Moonshot 未完成的更新。建议在每日更新 15 分钟后运行。")
        state = self.read_state()
        self.stop_if(state, 101)
        self.stop_if(state, 5, WFConditionalActionString="pending")
        self.vpn(False)
        self.write_state("idle")
        self.notify("上次更新没有正常结束，已请求断开 LocalDevVPN。请检查 SideStore 和灵动岛。")

    def update(self, pinned_sha=None):
        bootstrap = pinned_sha is not None
        self.builtin("comment", WFCommentActionText=(
            "仅用于从 17 升到 18，包的 SHA-256 已固定。装好后请改用「Moonshot 自动更新」。"
            if bootstrap else "读取真实构建号及灵动岛扩展。仅在有新版且安装包校验通过时使用 LocalDevVPN。"
        ) + " 请勿分享填写了私有源的副本。")
        self.questions.append({"Category": "Parameter", "ParameterKey": "WFTextActionText",
                               "ActionIndex": len(self.actions), "DefaultValue": "",
                               "Text": "粘贴 Marco Private Source 的完整订阅地址（以 /apps.json 结尾）。"})
        source = self.builtin("gettext", "订阅地址", WFTextActionText="")
        self.require(self.digest(source, "订阅地址校验"), self.source_hash, "请核对私有源订阅地址。")
        wifi = self.builtin("getwifi", "无线网络", WFNetworkDetailsNetwork="Wi-Fi", WFWiFiDetail="Network Name")
        self.stop_if(wifi, 101, "本次跳过，请连接 Wi-Fi 并允许快捷指令读取无线网络名称。")
        document = self.builtin("downloadurl", "私有源", WFURL=text(source), WFHTTPMethod="GET")
        # The publisher always puts Moonshot first. Fail closed if a different publisher reorders it.
        app = self.first(self.field(document, "apps"), "第一个应用")
        self.require(self.field(app, "bundleIdentifier"), MOON, "私有源首项不是 Moonshot，已停止。")
        latest = self.first(self.field(app, "versions"), "最新版本")
        version = self.field(latest, "version")
        build = self.field(latest, "buildVersion")
        checksum = self.field(latest, "sha256")
        for val, pattern in [(version, r"^[0-9]+\.[0-9]+\.[0-9]+$"), (build, r"^[1-9][0-9]{0,8}$"),
                             (checksum, r"^[a-f0-9]{64}$")]:
            matches = self.builtin("text.match", "格式检查", text=text(val),
                                   WFMatchTextPattern=pattern, WFMatchTextCaseSensitive=True)
            self.stop_if(matches, 101, "更新清单字段格式异常，已停止。")
        target = self.builtin("number", "目标构建", WFNumberActionNumber=ref(build))
        if bootstrap:
            self.stop_if(target, 5, "首次升级仅适用于构建 18。", WFNumberValue=18)
            self.require(checksum, pinned_sha, "构建 18 的校验值与首次发布不符。")
        else:
            installed = self.check("当前构建")
            self.stop_if(installed, 101, "无法确认已安装版本。")
            self.stop_if(target, 1, WFNumberValue=ref(installed))
        expected = self.builtin("text.replace", "限定下载地址", WFInput=text(source),
                                WFReplaceTextFind="/apps.json", WFReplaceTextCaseSensitive=True,
                                WFReplaceTextRegularExpression=False,
                                WFReplaceTextReplace=text("/Moonshot-", version, "-", build, ".ipa"))
        self.require(self.field(latest, "downloadURL"), expected, "下载地址与私有源不一致。")
        ipa = self.builtin("downloadurl", "Moonshot IPA", WFURL=text(expected), WFHTTPMethod="GET")
        self.require(self.digest(ipa, "安装包校验"), checksum, "安装包 SHA-256 校验失败，已停止。")
        self.stop_if(self.read_state(), 4, "上次更新尚未结束。如已中断，请运行「Moonshot 断开更新隧道」。",
                     WFConditionalActionString="pending")
        self.write_state("pending")
        self.vpn(True)
        self.builtin("delay", WFDelayTime=8)
        self.intent("SideStore", SIDE + "." + self.team, self.team, "InstallIPAIntent", ipaFile=ref(ipa))
        self.vpn(False)
        self.write_state("idle")
        if bootstrap:
            self.notify("SideStore 已返回安装成功。请运行「Moonshot 自动更新」检查构建 18 和灵动岛扩展。")
        else:
            self.builtin("delay", WFDelayTime=3)
            actual = self.check("安装后构建")
            self.stop_if(actual, 101, "更新后无法读取构建号。")
            self.stop_if(actual, 5, "安装后构建号不匹配，请检查 SideStore。", WFNumberValue=ref(target))
            self.notify(text("已更新至 ", version, "（", build, "），灵动岛扩展检查通过。"))

    def plist(self):
        return {"WFWorkflowActions": self.actions, "WFWorkflowImportQuestions": self.questions,
                "WFWorkflowClientVersion": "4018.0.4", "WFWorkflowMinimumClientVersion": 900,
                "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowTypes": [],
                "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
                "WFQuickActionSurfaces": [], "WFWorkflowHasShortcutInputVariables": False,
                "WFWorkflowHasOutputFallback": False,
                "WFWorkflowIcon": {"WFWorkflowIconGlyphNumber": 61440, "WFWorkflowIconStartColor": 4282601983}}


def generate(team, source_hash, pinned_sha, legacy=False):
    for kind, name in NAMES.items():
        flow = Workflow(team, source_hash, legacy)
        if kind == "cleanup":
            flow.cleanup()
        else:
            flow.update(pinned_sha if kind == "bootstrap" else None)
        yield name, flow.plist()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=Path.home()/".config/redlander/sidestore-source.json")
    parser.add_argument("--team", required=True, help="Team ID used by both SideStore and Moonshot")
    parser.add_argument("--bootstrap", type=Path, default=Path("target/Moonshot-0.2.4-18.ipa"))
    parser.add_argument("--output", type=Path, default=Path("target/Shortcuts"))
    parser.add_argument("--legacy-vpn", action="store_true", help="Use the separate Start and Stop intents")
    args = parser.parse_args()
    if not re.fullmatch("[A-Z0-9]{10}", args.team):
        parser.error("Expected the ten-character signing team")
    cfg = json.loads(args.config.read_bytes())
    base, token = cfg["base_url"].rstrip("/"), cfg["token"]
    if urlsplit(base).scheme != "https" or not re.fullmatch("[a-zA-Z0-9_-]+", token):
        parser.error("Expected a private HTTPS source")
    address = f"{base}/sidestore/{token}/apps.json"
    source_hash = hashlib.sha256(address.encode()).hexdigest()
    with zipfile.ZipFile(args.bootstrap) as ipa:
        for path, bundle in [("", MOON), ("PlugIns/MoonshotStatusWidget.appex/", MOON+".status")]:
            info = plistlib.loads(ipa.read("Payload/Moonshot.app/"+path+"Info.plist"))
            if (info["CFBundleIdentifier"], info["CFBundleVersion"], info["CFBundleShortVersionString"]) != (bundle, "18", "0.2.4"):
                parser.error("Unexpected bootstrap package")
    pin = hashlib.sha256(args.bootstrap.read_bytes()).hexdigest()
    args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output) as temp:
        for name, workflow in generate(args.team, source_hash, pin, args.legacy_vpn):
            raw = plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY)
            if address.encode() in raw or token in str(workflow):
                raise ValueError("Private source must never be sent for signing")
            unsigned = Path(temp)/"workflow.shortcut"
            unsigned.write_bytes(raw)
            output = Path(temp)/(name+".shortcut")
            subprocess.run(["shortcuts", "sign", "--mode", "anyone", "-i", unsigned, "-o", output], check=True)
            if not output.read_bytes().startswith(b"AEA1"):
                raise ValueError("Not a signed shortcut")
            output.replace(args.output/output.name)
            print(name, len(workflow["WFWorkflowActions"]), "actions signed")


if __name__ == "__main__":
    main()
