# 311 VoiceCH iPhone programėlė

> **Su mokama Apple Developer paskyra** (99 $/m.) programėlė diegiama per **TestFlight** – be kompiliuoti, be kabelio.
> Instrukcija – skyrius „TestFlight“ žemiau. Skyriai apie WSL/xtool reikalingi tik nemokamam Apple ID.

Programėlę kompiliuoja GitHub (Mac serveris) kiekvieną kartą, kai pakeičiamas `ios/` kodas.
Gatavas failas: **Releases → ios-latest → `311VoiceCH.ipa`**.
Jūsų kompiuteryje jis tik pasirašomas jūsų Apple ID ir įrašomas į iPhone.

## Vieną kartą: paruošti Windows kompiuterį (~30 min.)

### 1. WSL (Linux Windows'e)
PowerShell **kaip administratorius**:
```
wsl --install -d Ubuntu
```
Perkraukite kompiuterį, atsidarykite „Ubuntu“ ir susikurkite vartotoją bei slaptažodį.

### 2. USB perdavimas į WSL (usbipd)
PowerShell **kaip administratorius**:
```
winget install usbipd
```
Prijunkite iPhone kabeliu, telefone paspauskite **Pasitikėti (Trust)**. Tada:
```
usbipd list
```
Raskite eilutę „Apple Mobile Device…“ ir jos BUSID (pvz. `2-3`):
```
usbipd bind --busid 2-3
usbipd attach --wsl --busid 2-3
```
`attach` reikia kartoti kiekvieną kartą prijungus telefoną.

### 3. xtool (Ubuntu lange)
```
sudo apt-get update && sudo apt-get install -y usbmuxd libimobiledevice-utils curl libfuse2
curl -fL "https://github.com/xtool-org/xtool/releases/latest/download/xtool-$(uname -m).AppImage" -o xtool
chmod +x xtool && sudo mv xtool /usr/local/bin/
sudo usbmuxd
ideviceinfo | head -3        # turi parodyti jūsų iPhone pavadinimą
```

### 4. Prisijungti prie Apple
```
xtool auth login
```
Pasirinkite **Password** ir įveskite Apple ID, slaptažodį ir 2FA kodą.
Patarimas: xtool autoriai siūlo naudoti atskirą (antrą) Apple ID.

### 5. iPhone: kūrėjo režimas
**Nustatymai → Privatumas ir sauga → Kūrėjo režimas (Developer Mode) → Įjungti**, telefonas persikraus.

## Įdiegti / atnaujinti programėlę
Ubuntu lange:
```
curl -fL https://github.com/sauliusmazrimo-cmyk/racija/releases/download/ios-latest/311VoiceCH.ipa -o 311VoiceCH.ipa
sudo usbmuxd
xtool install 311VoiceCH.ipa
```
Pirmą kartą telefone: **Nustatymai → Bendrieji → VPN ir įrenginių valdymas → jūsų Apple ID → Pasitikėti**.

**Su nemokamu Apple ID programėlė veikia 7 dienas** – po to tiesiog pakartokite 3 komandas aukščiau.

## Jei nesimato telefono
Jei `xtool install` rašo `muxError` – žr. https://github.com/xtool-org/xtool/issues/19 (vietoj usbipd naudojamas iTunes ryšys).

## Kas veikia
- Visa racijos sąsaja (ta pati kaip Android)
- Kalbėjimas: mikrofonas per iPhone kodą (veikia ir užrakinus ekraną)
- Ausinių / Bluetooth mygtukas: paspaudimas – kalbi, kitas paspaudimas – baigi
- Monoklis (BLE) su PTT mygtuku
- Meshtastic (LoRa) – STOP ir komandos be interneto
- GPS (ir užrakinus ekraną), kompasas
- STOP signalas: garsas, vibracija, pranešimas užrakintame ekrane

Grįžus į programėlę po >15 s fone parodoma diagnostika („Fone … s: puslapis veikė …“) – pagal ją matome, ar iOS neužmigdo ryšio.

---

# TestFlight (mokama Apple Developer paskyra)

Viską daro GitHub: kiekvienas `ios/` pakeitimas → sukompiliuojama, pasirašoma ir įkeliama į TestFlight.
Telefonuose programėlė atsinaujina per TestFlight programėlę.

## 1. Apple Developer svetainėje (developer.apple.com → Account)
1. **Certificates, Identifiers & Profiles → Identifiers → +** → *App IDs* → *App*
   - Description: `311 VoiceCH`, Bundle ID (Explicit): `lt.voicech311`
   - Capabilities: pažymėti **Push Notifications** ir **Push to Talk** → Register
2. **Keys → +** → pavadinimas `APNs`, pažymėti **Apple Push Notifications service (APNs)** → Register → **Download** (.p8 failą galima parsisiųsti tik vieną kartą!). Užsirašyti **Key ID**.
3. Viršuje dešinėje (arba Membership details) užsirašyti **Team ID** (10 simbolių).

## 2. App Store Connect (appstoreconnect.apple.com)
1. **Apps → + → New App**: iOS, pavadinimas pvz. `311 VoiceCH` (jei užimtas – `311 VoiceCH Racija`), kalba lietuvių, Bundle ID `lt.voicech311`, SKU `voicech311`.
2. **Users and Access → Integrations → App Store Connect API → Team Keys → +**: pavadinimas `GitHub`, prieiga **Admin** → **Download API Key** (.p8, tik vieną kartą). Užsirašyti **Key ID** ir viršuje esantį **Issuer ID**.

## 3. GitHub → racija → Settings → Secrets and variables → Actions
| Name | Reikšmė |
|---|---|
| `ASC_KEY_ID` | App Store Connect API Key ID |
| `ASC_ISSUER_ID` | Issuer ID |
| `ASC_KEY_P8` | viso API .p8 failo tekstas (su BEGIN/END eilutėmis) |
| `APPLE_TEAM_ID` | Team ID |

## 4. Railway → racija serveris → Variables
| Name | Reikšmė |
|---|---|
| `APNS_KEY` | viso APNs .p8 failo tekstas |
| `APNS_KEY_ID` | APNs Key ID |
| `APNS_TEAM_ID` | Team ID |

Be šių kintamųjų serveris veikia kaip anksčiau, tik iPhone'ai nepabunda, kai kalba kiti.

## 5. Paleisti
GitHub → **Actions → iOS programa → Run workflow** (arba bet koks `ios/` pakeitimas). Po ~15 min. build atsiras App Store Connect → TestFlight.
Pirmą kartą App Store Connect paklaus apie šifravimą (Export Compliance) – atsakyti ir build bus paruoštas.

## 6. Žmonių pakvietimas
- **Saviems (iki 100, be Apple peržiūros):** TestFlight → *Internal Testing* → + grupė → pridėti žmones (jie turi būti App Store Connect vartotojai: Users and Access → + su role *Developer* arba *Marketing*).
- **Viešai nuorodai:** TestFlight → *External Testing* → grupė → *Public Link*. Pirmam build reikia Apple peržiūros (~1 d.).
Telefone: įdiegti **TestFlight** iš App Store → atidaryti kvietimą → *Install*.
