#!/usr/bin/env python3
"""Configure HomaGram Android permissions, Flutter v2 embedding and notification resources."""
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

manifest = Path("android/app/src/main/AndroidManifest.xml")
res = Path("android/app/src/main/res")
android_ns = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", android_ns)
android = f"{{{android_ns}}}"


def local_name(element: ET.Element) -> str:
    return element.tag.rsplit("}", 1)[-1]


def direct_children(parent: ET.Element, tag_name: str):
    return [item for item in list(parent) if local_name(item) == tag_name]


def set_metadata(application: ET.Element, name: str, value: str) -> None:
    item = next((entry for entry in direct_children(application, "meta-data")
                 if entry.get(android + "name") == name), None)
    if item is None:
        item = ET.SubElement(application, "meta-data")
        item.set(android + "name", name)
    item.set(android + "value", value)


def write_notification_resources() -> None:
    drawable, values, raw = res / "drawable", res / "values", res / "raw"
    for folder in (drawable, values, raw):
        folder.mkdir(parents=True, exist_ok=True)
    (drawable / "ic_stat_homagram.xml").write_text(
        """<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">
    <path android:fillColor="#FFFFFFFF"
        android:pathData="M4,3h3v7h10V3h3v18h-3v-8H7v8H4z" />
</vector>
""", encoding="utf-8")
    (values / "homagram_notification_colors.xml").write_text(
        "<resources>\n    <color name=\"homagram_notification_color\">#3195F5</color>\n</resources>\n",
        encoding="utf-8")
    (raw / "keep.xml").write_text(
        """<resources xmlns:tools="http://schemas.android.com/tools"
    tools:keep="@drawable/ic_stat_homagram" />
""", encoding="utf-8")


def main() -> int:
    if not manifest.exists():
        print(f"Android manifest not found: {manifest}", file=sys.stderr)
        return 1
    tree = ET.parse(manifest)
    root = tree.getroot()
    required_permissions = (
        "android.permission.INTERNET",
        "android.permission.RECORD_AUDIO",
        "android.permission.POST_NOTIFICATIONS",
        "android.permission.WRITE_EXTERNAL_STORAGE",
    )
    for permission_name in required_permissions:
        if not any(item.get(android + "name") == permission_name
                   for item in direct_children(root, "uses-permission")):
            permission = ET.Element("uses-permission")
            permission.set(android + "name", permission_name)
            if permission_name == "android.permission.WRITE_EXTERNAL_STORAGE":
                permission.set(android + "maxSdkVersion", "29")
            root.insert(0, permission)
    application = next((item for item in direct_children(root, "application")), None)
    if application is None:
        print("application element not found in AndroidManifest.xml", file=sys.stderr)
        return 1

    # Flutter 3.35+ requires the v2 embedding marker in the app manifest.
    # Explicitly set it here so generated scaffolds and merged manifests stay valid.
    set_metadata(application, "flutterEmbedding", "2")

    activities = direct_children(application, "activity")
    activity = next((item for item in activities
                     if item.get(android + "name", "").endswith("MainActivity")), None)
    if activity is None:
        for candidate in activities:
            actions = {
                node.get(android + "name")
                for intent in direct_children(candidate, "intent-filter")
                for node in direct_children(intent, "action")
            }
            categories = {
                node.get(android + "name")
                for intent in direct_children(candidate, "intent-filter")
                for node in direct_children(intent, "category")
            }
            if ("android.intent.action.MAIN" in actions and
                    "android.intent.category.LAUNCHER" in categories):
                activity = candidate
                break
    if activity is None and activities:
        activity = activities[0]
    if activity is None:
        print("No Android activity found in AndroidManifest.xml", file=sys.stderr)
        return 1

    configured = any(
        data.get(android + "scheme") == "homagram"
        for intent in activity.findall("intent-filter")
        for data in intent.findall("data")
    )
    if not configured:
        intent = ET.SubElement(activity, "intent-filter")
        ET.SubElement(intent, "action").set(android + "name", "android.intent.action.VIEW")
        ET.SubElement(intent, "category").set(android + "name", "android.intent.category.DEFAULT")
        ET.SubElement(intent, "category").set(android + "name", "android.intent.category.BROWSABLE")
        ET.SubElement(intent, "data").set(android + "scheme", "homagram")

    application.set(android + "label", "HomaGram")
    application.set(android + "icon", "@mipmap/ic_launcher")
    application.attrib.pop(android + "roundIcon", None)
    set_metadata(application, "firebase_messaging_installation_id_enabled", "true")
    set_metadata(application, "com.google.firebase.messaging.default_notification_icon",
                 "@drawable/ic_stat_homagram")
    set_metadata(application, "com.google.firebase.messaging.default_notification_color",
                 "@color/homagram_notification_color")
    set_metadata(application, "com.google.firebase.messaging.default_notification_channel_id",
                 "homagram_general")
    cropper_name = "com.yalantis.ucrop.UCropActivity"
    if not any(item.get(android + "name") == cropper_name
               for item in direct_children(application, "activity")):
        cropper = ET.SubElement(application, "activity")
        cropper.set(android + "name", cropper_name)
        cropper.set(android + "screenOrientation", "portrait")
        cropper.set(android + "theme", "@style/Theme.AppCompat.Light.NoActionBar")

    write_notification_resources()
    tree.write(manifest, encoding="utf-8", xml_declaration=True)

    # Fail fast with an actionable diagnostic if the v2 marker is ever removed.
    check = ET.parse(manifest).getroot()
    app = next((item for item in direct_children(check, "application")), None)
    embedding = next((item for item in direct_children(app, "meta-data")
                      if item.get(android + "name") == "flutterEmbedding"), None)
    if embedding is None or embedding.get(android + "value") != "2":
        print("Android manifest must declare flutterEmbedding=2.", file=sys.stderr)
        return 1

    print(f"Configured {manifest}: Flutter embedding v2 and HomaGram notification resources.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
