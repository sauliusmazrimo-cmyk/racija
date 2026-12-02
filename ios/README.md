# 311 VoiceCH iPhone programėlė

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

