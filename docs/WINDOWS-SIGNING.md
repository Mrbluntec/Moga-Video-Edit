# Windows code signing: what is needed (nothing is signed yet)

Status: `MogaVideoEdit-1.0.0-Setup.exe` and `moga_video_edit.exe` are **unsigned**. Windows SmartScreen shows
"Windows protected your PC / Unknown publisher" and the UAC prompt reads "Unknown publisher". This page says what to
buy, how to sign, and where the signing steps plug into `windows/tools/`. No certificate exists and no signing was run.
Prices and policies below are from general knowledge, not checked against a vendor today: confirm them before buying.

## 1. Which certificate

| | OV (Organization Validation) | EV (Extended Validation) | Azure Trusted Signing |
|---|---|---|---|
| Identity checked | Legal entity (or an individual with an IV certificate) | Legal entity, stricter vetting | Identity validated by Microsoft |
| Private key | Since June 2023 must live on hardware: USB token/HSM, or the CA's cloud HSM | Always hardware (token or cloud HSM) | Held by Microsoft; no key to manage |
| Rough cost (assumption) | USD 200-400 per year | USD 300-600 per year | about USD 10 per month |
| SmartScreen | Reputation builds with downloads of that signed file/publisher; warnings fade slowly | Used to give immediate reputation; Microsoft no longer promises that, so do not count on it | Short-lived certificates, reputation attaches to the validated identity |
| CI use | Needs the token or a cloud-HSM signing service; awkward on hosted runners | Same | Designed for CI (GitHub Actions/Azure CLI) |

Recommendation: for a small team with a single maintainer, an **OV certificate from a CA that offers a cloud HSM**
(no USB token to plug into the build PC) or **Azure Trusted Signing** if the owner's country and entity type are
eligible (eligibility was limited to a few countries when last checked; verify for Ecuador). An EV certificate only pays
off when a company needs the extra vetting or a driver/kernel signing requirement; it is not required for a normal app.
The Subject in the certificate (organization name) is what users see as "Verified publisher": it must match the
legal entity that will publish the installer (the installer's `AppPublisher` is currently `Moga`).

SmartScreen reputation is earned by downloads over time. A signed file with no reputation can still show a warning
for a while; signing is still needed to get a named publisher and to stop the "unknown publisher" UAC text.

## 2. Always timestamp

Add `/tr <RFC 3161 server> /td SHA256` so that signatures stay valid after the certificate expires. Examples of
public servers: `http://timestamp.digicert.com`, `http://timestamp.sectigo.com`.

## 3. signtool steps (SDK already on this PC: `C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\signtool.exe`)

Order matters: sign the binaries first, then build the installer, then sign the installer (and its uninstaller).

1. Build the Release exe and run `windows\tools\package.ps1` (produces `windows\dist\MogaVideoEdit`).
2. Sign our own binary (and optionally any third-party DLL that is unsigned; vendors' own signatures must be left alone):

   ```
   signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /n "<Subject name of the certificate>" windows\dist\MogaVideoEdit\moga_video_edit.exe
   ```

   With a token/cloud HSM, use the vendor's CSP/KSP options (`/csp`, `/kc`, `/sha1 <thumbprint>` instead of `/n`).
   With Azure Trusted Signing use `/dlib Azure.CodeSigning.Dlib.dll /dmdf metadata.json` from the Trusted Signing client tools.
3. Build the installer with Inno Setup signing enabled (section 4).
4. Check the result:

   ```
   signtool verify /pa /v windows\dist\installer\MogaVideoEdit-1.0.0-Setup.exe
   ```

   Also look at file Properties > Digital Signatures, and install once on a clean PC to see the SmartScreen text.

## 4. Where to hook it in this repo

- `windows/tools/package.ps1`: after the `Copy-Item $exe $OutDir` / windeployqt block and before the "Smoke test", add an
  optional `-SignCommand` parameter and run it on `$OutDir\moga_video_edit.exe` (so the smoke test runs the signed file).
- `windows/tools/make-installer.ps1`: add an optional `-SignTool "<full signtool sign line without the file>"` parameter and pass
  it to ISCC as `/Smoga="$SignTool `$f"` (Inno Setup substitutes `$f` with each file to sign). After ISCC returns, run
  `signtool verify /pa` on `dist\installer\MogaVideoEdit-<ver>-Setup.exe` and fail the build if it is not signed
  when `-SignTool` was given.
- `windows/installer/MogaVideoEdit.iss` `[Setup]`: add

  ```
  SignTool=moga
  SignedUninstaller=yes
  ```

  guarded by `#ifdef SignInstaller` so unsigned local builds keep working (`ISCC /DSignInstaller=1 /Smoga="..."`).
  `SignedUninstaller=yes` signs `unins000.exe`, which otherwise stays unsigned inside a signed installer.
- Keep the certificate password/PIN and any token credentials in the CI secret store, never in the repository or in
  `windows/tools`. A cloud HSM or Trusted Signing needs only a service credential, not a key file.

## 5. Checklist before the first signed release

1. Decide the publishing entity and buy/validate the certificate (1 to 10 working days for OV/EV vetting).
2. Set `AppPublisher` in the `.iss` to the exact legal name in the certificate Subject.
3. Add the hooks above, sign `moga_video_edit.exe`, rebuild the installer, sign it, `signtool verify /pa`.
4. Publish the SHA-256 of the signed installer (as done for the unsigned 0.1.0 preview).
5. Submit the first signed installer to Microsoft Security Intelligence (false-positive/SmartScreen feedback) if it still warns.
