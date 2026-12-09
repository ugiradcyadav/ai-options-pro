import base64
import os
import re
import subprocess
import sys


def main():
    ks_b64 = os.environ.get("SADHU_KEYSTORE_B64", "").strip()
    ks_pass = os.environ.get("SADHU_KEYSTORE_PASS", "").strip()
    ks_alias = os.environ.get("SADHU_KEY_ALIAS", "sadhu_release").strip()
    key_pass = os.environ.get("SADHU_KEY_PASS", "").strip() or ks_pass

    if not ks_b64 or not ks_pass:
        raise RuntimeError(
            "Missing SADHU_KEYSTORE_B64 / SADHU_KEYSTORE_PASS GitHub Secrets."
        )

    ks_path = "android/app/sadhu_release.p12"
    os.makedirs(os.path.dirname(ks_path), exist_ok=True)
    with open(ks_path, "wb") as f:
        f.write(base64.b64decode(ks_b64))

    # Verify keystore integrity with keytool before Gradle runs
    subprocess.run(
        [
            "keytool",
            "-list",
            "-keystore",
            ks_path,
            "-storetype",
            "PKCS12",
            "-storepass",
            ks_pass,
            "-alias",
            ks_alias,
        ],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    print(f"Verified permanent PKCS12 keystore (alias={ks_alias}) at {ks_path}")

    with open("android/key.properties", "w") as pf:
        pf.write(f"storePassword={ks_pass}\n")
        pf.write(f"keyPassword={key_pass}\n")
        pf.write(f"keyAlias={ks_alias}\n")
        pf.write("storeFile=sadhu_release.p12\n")
        pf.write("storeType=PKCS12\n")

    patched_any = False
    for gpath in ["android/app/build.gradle", "android/app/build.gradle.kts"]:
        if not os.path.exists(gpath):
            continue
        with open(gpath, "r") as f:
            txt = f.read()
        is_kts = gpath.endswith(".kts")

        if "sadhu_release.p12" not in txt:
            if is_kts:
                signing_block = """    signingConfigs {
        create("release") {
            val props = java.util.Properties()
            val propFile = rootProject.file("key.properties")
            if (propFile.exists()) {
                propFile.inputStream().use { props.load(it) }
            }
            storeFile = file(props.getProperty("storeFile", "sadhu_release.p12"))
            storePassword = props.getProperty("storePassword", "")
            keyAlias = props.getProperty("keyAlias", "sadhu_release")
            keyPassword = props.getProperty("keyPassword", "")
            storeType = "PKCS12"
        }
    }
"""
            else:
                signing_block = """    signingConfigs {
        release {
            def props = new java.util.Properties()
            def propFile = rootProject.file("key.properties")
            if (propFile.exists()) {
                propFile.withInputStream { props.load(it) }
            }
            storeFile = file(props.getProperty("storeFile", "sadhu_release.p12"))
            storePassword = props.getProperty("storePassword", "")
            keyAlias = props.getProperty("keyAlias", "sadhu_release")
            keyPassword = props.getProperty("keyPassword", "")
            storeType = "PKCS12"
        }
    }
"""
            assert "android {\n" in txt, f"android block not found in {gpath}"
            txt = txt.replace("android {\n", "android {\n" + signing_block, 1)

        if is_kts:
            txt, n = re.subn(
                r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
                'signingConfig = signingConfigs.getByName("release")',
                txt,
            )
            if n == 0 and 'signingConfigs.getByName("release")' not in txt:
                txt = txt.replace(
                    "release {\n",
                    'release {\n            signingConfig = signingConfigs.getByName("release")\n',
                    1,
                )
        else:
            txt, n = re.subn(
                r"signingConfig\s*=?\s*signingConfigs\.debug",
                "signingConfig = signingConfigs.release",
                txt,
            )
            if n == 0 and "signingConfigs.release" not in txt:
                txt = txt.replace(
                    "release {\n",
                    "release {\n            signingConfig = signingConfigs.release\n",
                    1,
                )

        with open(gpath, "w") as f:
            f.write(txt)
        patched_any = True
        print(f"Patched {gpath} with permanent release signingConfig.")

    assert patched_any, "No android/app/build.gradle(.kts) found to patch"


if __name__ == "__main__":
    main()
