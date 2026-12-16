# azure-rapportkit

[![CI](https://github.com/marcurell/azure-rapportkit/actions/workflows/ci.yml/badge.svg)](https://github.com/marcurell/azure-rapportkit/actions/workflows/ci.yml)

*English: [README.md](README.md)*

Ett PowerShell-script som tar fram underlag inför en Azure-genomgång. Det hämtar verktygen, loggar in, kör tre gratis verktyg som bara läser och sammanfattar resultatet i en HTML-rapport. Scriptets egna meddelanden i fönstret är på engelska; **rapporten** kan fås på svenska eller engelska (se [Rapportens språk](#rapportens-språk)).

| Verktyg | Vad det ger |
|---|---|
| [Azure Governance Visualizer](https://github.com/Azure/Azure-Governance-Visualizer) | Management groups, policies, rolltilldelningar |
| [azqr](https://github.com/Azure/azqr) | Rekommendationer per resurs, Advisor, Defender |
| [Maester](https://maester.dev) (valfritt) | Tester av Entra ID: MFA, Conditional Access, privilegierade roller |

Scriptet **skriver inget i Azure-resurser eller i Entra-konfigurationen**. Det gör däremot följande, vilket är bra att veta: det installerar verktyg på datorn, skapar inloggningssessioner (som syns i tenantens loggar), kräver att en administratör godkänner läsbehörigheter för Maester (admin consent, en ändring i tenanten), och sparar konfidentiella resultat lokalt. Scriptet är en fil plus några filer i `lib\`, så det är lätt att läsa igenom innan du kör det. Verktygen och deras licenser finns i [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Snabbstart: ett kommando

Öppna PowerShell eller PowerShell ISE och klistra in blocket nedan. Det laddar ner koden från den senaste releasen (utan git), packar upp den, avblockerar filerna och startar scriptet i ett nytt PowerShell-fönster. Följ instruktionerna i det fönstret.

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$dest = Join-Path $env:USERPROFILE 'rapportkit-kit'
$zip  = Join-Path $env:TEMP 'azure-rapportkit.zip'
New-Item -ItemType Directory -Force $dest | Out-Null
Invoke-WebRequest 'https://github.com/marcurell/azure-rapportkit/archive/refs/tags/v1.7.0.zip' -OutFile $zip
Expand-Archive $zip $dest -Force
Get-ChildItem $dest -Recurse | Unblock-File
$script = Join-Path $dest 'azure-rapportkit-1.7.0\Run-Rapportkit.ps1'
$arg = '-NoExit -ExecutionPolicy Bypass -File "' + $script + '"'
Start-Process powershell -ArgumentList $arg
```

Varför ett nytt fönster: PowerShell ISE klarar inte inloggningsfönster och frågor från PowerShell 7, så scriptet ska inte köras direkt i ISE.

Du behöver ha tenant-ID:t till hands (Entra ID > Overview > Tenant ID). Scriptet frågar efter det, och därefter öppnas två inloggningsfönster i webbläsaren.

## Ladda ner manuellt

Vill du inte använda kommandot ovan: gå till **Releases** i det här repot och ladda ner `Source code (zip)` för senaste versionen.

1. Spara zippen, högerklicka på den, välj **Egenskaper**, kryssa i **Avblockera** och klicka OK. (Windows blockerar annars script som hämtats från internet.)
2. Högerklicka på zippen och välj **Extrahera alla**.
3. Fortsätt med "Kör scriptet" nedan.

Vill du hellre använda git: `git clone https://github.com/marcurell/azure-rapportkit.git`

## Kör scriptet

Öppna ett vanligt PowerShell-fönster (inte ISE) i mappen med scriptet. Windows PowerShell 5.1 räcker: scriptet installerar PowerShell 7 (eller uppdaterar den, om den är äldre än 7.4) och startar om sig självt där. Kör:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\Run-Rapportkit.ps1
```

Under körningen visar scriptet en ruta per steg (`STEP 3 OF 10`) med förloppsstapel, färgade statusetiketter (`OK`, `WARNING`, `MISSING`, `FAILED`) och `TODO` när något är ditt att göra. Det avslutar med en sammanfattningsruta med tid per verktyg. Visas ramarna fel i din konsol: kör med `-Plain`. Frågor besvaras med `y` eller `n` (`j` och `ja` fungerar också som ja).

Scriptet frågar först **var resultatet ska sparas** (förslag: `%USERPROFILE%\rapportkit`). Det varnar om mappen ligger i OneDrive (synkas till molnet) eller under Dokument/Skrivbord (Windows kan blockera skrivning). Ange `-OutputRoot <mapp>` för att hoppa över frågan.

## Rapportens språk

Rapportens text finns på svenska (`sv`) och engelska (`en`). Scriptets egna meddelanden i fönstret är alltid på engelska. Språket väljs, i den här ordningen, av:

1. `-ReportLanguage <kod>` på `Run-Rapportkit.ps1` (`-ReportLanguage sv`),
2. `"language"` i `branding\theme.json`,
3. annars engelska.

Texterna ligger i språkpaket: `lang\en.psd1` (basen, alla nycklar ska finnas där) och `lang\sv.psd1`. En nyckel som saknas i en översättning faller tillbaka på engelska. Lägg till ett språk genom att kopiera `lang\en.psd1` till `lang\<kod>.psd1`, översätta värdena (behåll platshållarna `{0}`, `{1}` och nycklar som slutar på `.html` som HTML) och köra `-ReportLanguage <kod>`. Testerna kontrollerar att alla paket har samma nycklar och platshållare som `en.psd1`. Bygg om en äldre körning på ett annat språk utan att köra verktygen igen: `.\Run-Rapportkit.ps1 -ReportOnly -Period 2026-10 -ReportLanguage en`.

## Resultat och loggar

Allt hamnar i `<resultatmapp>\<år-månad>\`:

| Fil | Innehåll |
|---|---|
| `rapport.html` (+ sex sidor) | Rapporten i en gemensam stil: **Översikt**, **Struktur** (managementgrupper, prenumerationer, virtuella nät och peerings), **Styrning**, **Resurser**, **Entra ID**, **Defender & kostnad** och **Om körningen**. Varje sida är fristående (stil och logga ligger inbäddade) och hämtar inget från internet |
| `azgovviz\`, `azqr\`, `maester\` | Verktygens egna rapporter |
| `portal\` | Defender- och kostnadsdata som CSV (inklusive Secure Score per kontroll) |
| `struktur\` | Managementgrupper, virtuella nät, peerings och nätverksnoder som CSV |
| `followup\` | Data för den månadsvisa uppföljningen som CSV (ingår inte i rapporten): kundprenumerationer, larmregler, privilegierade roller, PIM-aktiveringar, ändringar, backup och policyefterlevnad, plus `followup.json` (period, konfiguration och status per källa) |
| `package\` | Körpaketet (`manifest.json` och `data\*.jsonl`) som jämförelsen mellan körningar bygger på. Skrivs inte i en anonymiserad körning |
| `rapportkit.log` | Rensad logg med tidsstämpel och nivå |
| `rapportkit-console.log` | Hela konsolutskriften inklusive verktygens text (felsökning; tas inte med i zippen) |
| `run-summary.json` | Maskinläsbar sammanfattning: versioner, tid per steg, status, varningar, slutkod. `-ReportOnly` behåller den ursprungliga körningens sammanfattning och lägger till ombyggnaden under `reportRebuilds` |

Utanför mappen: `rapportkit_<tenant>_<år-månad>.zip.rkenc` med en `.sha256`-fil, så att mottagaren kan kontrollera att filen kommit fram oförändrad (stäng av med `-NoZip`). Zippen innehåller den senaste körningen av varje verktyg; tidigare körningar i samma mapp finns kvar på disken. Kryptering är **valfri**: scriptet frågar i början om paketet ska krypteras, och svarar du ja är filen **lösenordskrypterad** (AES-256) med ett lösenord du anger (minst 12 tecken, bekräftas två gånger). Svarar du nej (eller använder `-NoEncrypt`) blir det en vanlig `.zip`. Den som kör skickar filen och lösenordet på **olika vägar** (till exempel filen via e-post och lösenordet via SMS). Mottagaren packar upp med `Unprotect-Rapportkit.ps1` (se nedan). Mappen med okrypterade resultat ligger kvar på datorn som körde scriptet och bör tas bort när den inte behövs längre. `-NoEncrypt` ger en vanlig zip (bara om resultatet inte lämnar datorn).

### Packa upp ett krypterat paket

```powershell
.\Unprotect-Rapportkit.ps1 -Path C:\Temp\rapportkit_00000000_2026-10.zip.rkenc
```

Scriptet kontrollerar `.sha256`-filen om den ligger bredvid, frågar efter lösenordet och packar upp i en mapp bredvid filen. Fel lösenord eller en ändrad fil ger ett tydligt fel. Har paketet sökvägar längre än 260 tecken (Governance Visualizer döper sina filer efter policyerna) packar Windows PowerShell 5.1 upp med `tar.exe`, som följer med Windows. Går uppackningen ändå inte sparas den dekrypterade zippen bredvid målmappen. Formatet är ett eget, men bygger bara på standardfunktioner i .NET: PBKDF2-HMAC-SHA256 (600 000 varv) för nycklarna, AES-256-CBC och HMAC-SHA256 (encrypt-then-MAC). Det är inte granskat av tredje part: välj ett långt lösenord.

**Utloggning:** scriptet loggar ut de sessioner (Azure CLI, Azure PowerShell, Microsoft Graph) som det själv skapade när det är klart. En inloggning som fanns innan rörs inte. Stäng av med `-KeepLogin`.

## Månadsvis uppföljning

Steg 9 samlar också in data för en månadsvis uppföljning, per prenumeration. Datan **ingår inte i rapporten**: den sparas i `followup\` och i körpaketet i `package\`, som underlag för en separat uppföljningsrapport. Allt är läsning och kräver bara Reader:

| Mätvärde | Källa |
|---|---|
| Kundprenumerationer | Resource Graph: taggar och management groups ovanför varje prenumeration, enligt konfigurationsfilen |
| Larmregler och åtgärdsgrupper | Resource Graph. En regel räknas för prenumerationen den ligger i och för de prenumerationer den övervakar |
| Privilegierade rolltilldelningar (Owner, Contributor, User Access Administrator, Role Based Access Control Administrator): permanenta, tidsbegränsade, berättigade och aktiverade | Azure Resource Manager (PIM-gränssnitten för Azure-roller). En tenant utan PIM har bara permanenta tilldelningar; går gränssnitten inte att läsa av annat skäl används den vanliga listan, och då räknas allt som permanent |
| PIM-aktiveringar av Azure-roller, med motivering | Azure Resource Manager |
| Ändringar: lyckade skriv- och raderingsoperationer, uppdelade på manuella (användare), pipelinens och andra applikationers | Aktivitetsloggen |
| Backup: skyddade objekt, senaste backupens status, virtuella maskiner utan backup, backup- och återställningsjobb | Resource Graph |
| Policyefterlevnad i procent | Policy Insights |

Ändringar, PIM-aktiveringar och backupjobb hämtas från **första dagen i föregående månad** fram till körningen, så att förra månaden alltid är komplett (aktivitetsloggen sparas i 90 dagar). Status per källa finns i `followup\followup.json` och `run-summary.json`; en källa som inte gick att läsa ger inga mätvärden i körpaketet, aldrig en nolla.

### Konfigurationsfil

Kopiera `rapportkit.config.example.json` till `rapportkit.config.json` bredvid scriptet (eller ange `-ConfigFile <sökväg>`) och fyll i:

```json
{
  "customerSubscriptions": {
    "managementGroups": ["mg-customers"],
    "tag": { "name": "customer", "value": "*" },
    "subscriptionIds": []
  },
  "breakGlassAccounts": ["breakglass1@contoso.onmicrosoft.com"],
  "pipelineIdentities": ["<objekt-ID eller applikations-ID>"]
}
```

- **`customerSubscriptions`**: en prenumeration är en kundprenumeration om den ligger under någon av management groups (ID eller visningsnamn), har taggen (`"*"` = vilket värde som helst; värdet visas som kundens namn) eller finns bland ID:na. Kundmarkeringen följer med i körpaketet (`scopes`).
- **`breakGlassAccounts`**: nödkonton (objekt-ID, inloggningsnamn eller visningsnamn). Deras privilegierade tilldelningar visas men räknas inte.
- **`pipelineIdentities`**: pipelinens identiteter (objekt-ID, applikations-ID eller inloggningsnamn). Deras ändringar räknas inte som manuella.
- **`lookbackDays`** (valfri): antal dagar bakåt istället för första dagen i föregående månad, högst 89.

Alla nycklar är valfria. Utan filen samlas allt in för alla prenumerationer, men ingen markeras som kundprenumeration. Filen läses i steg 1, så ett fel i den syns innan den långa körningen börjar (som varning i konsolen och loggen). `rapportkit.config.json` ligger i `.gitignore` eftersom den namnger konton i en riktig miljö.

## Utseende (branding)

Rapporten är en flersidig webbplats i en gemensam stil, med navigering, ljust och mörkt läge (följer läsarens inställning) och utskriftsläge. Knappen "Spara hela rapporten som PDF" öppnar en sammanställning av alla sidor (`rapport-komplett.html`) och visar utskriftsdialogen.

Utseendet är **filerna i mappen `branding\`** (`theme.json`, logga, bakgrund, `custom.css`). Det finns ingen flagga: byt filerna så blir det ett nytt utseende. Standard är Moln på svenska. För en annan profil byter du filerna i `branding\` och bygger om rapporten av befintliga resultat, utan att köra verktygen igen:

```powershell
.\Run-Rapportkit.ps1 -ReportOnly -Period 2026-10
```

Se [branding/README.md](branding/README.md) för filerna och fälten i `theme.json`. Saknas eller är något ogiltigt används inbyggda standardvärden och scriptet varnar. Ett exempel på en annan profil finns i `branding-exempel\neutral`.

**Verktygens egna rapporter** (Governance Visualizer, Maester, azqr:s Excel) går inte att göra om till samma stil, så de länkas som fördjupning och öppnas i nytt fönster. Observera att Governance Visualizers egen rapport hämtar sin stil, sina skript och sina ikoner från internet (bland annat `www.azadvertizer.net` och `cdnjs.cloudflare.com`), och därför inte visas rätt offline. Sidorna i det här kitet gör inga externa anrop. Governance Visualizer körs med `-StatsOptOut`, så den skickar ingen användningsstatistik till Microsoft, och Maester med `-DisableTelemetry`, så inte heller den skickar någon användningsstatistik (utan flaggan skickar Maester tenant-ID till sina statistiktjänster vid varje körning; kitversioner före 1.6.0 stängde inte av det).

## Anonymiserad rapport

Välj det här när resultatet ska visas eller skickas vidare: scriptet frågar i början ("Vill du ha en ANONYMISERAD rapport ... säker att dela?", eller använd `-Anonymize`; `-Yes` betyder nej). En anonymiserad körning sparar **bara den anonymiserade rapporten**:

- verktygen körs i en tillfällig arbetsmapp, och när körningen är klar raderas allt med riktiga namn: den vanliga rapporten, verktygens egna rapporter (azqr, Governance Visualizer, Maester), datafilerna, `run-summary.json` och loggarna,
- kvar blir `<resultatmapp>\<år-månad>-anonym\` (öppna `rapport.html`; knappen "Spara hela rapporten som PDF" ger en PDF) och en zip av den, `rapportkit_anonym_<år-månad>.zip`. Zippen har ingen del av tenant-ID:t i namnet och är inte krypterad (det finns inget i den att skydda; ange `-ZipPassword` om du vill ha den krypterad ändå),
- avbryts körningen halvvägs, eller går det inte att bygga den anonyma rapporten, blir arbetsmappen kvar (där finns loggen) och scriptet säger var den ligger. Den innehåller riktiga namn: ta bort den när du är klar.

Det som byts ut i rapporten:

- användare, grupper, tjänsteprinciper, prenumerationer, management groups, resursgrupper och resurser byts mot alias som "Användare 3" och "Prenumeration 1" (samma namn får alltid samma alias),
- namnet på en policytilldelning byts mot namnet på den inbyggda policyn den tilldelar (offentlig text), och en egen policy får ett alias som "Egen policy 1",
- alla GUID, e-postadresser, `*.onmicrosoft.com`-adresser och IP-adresser byts ut, även sådana som inte samlats in,
- dator, konto och sökvägar på sidan Om körningen döljs,
- länkar till verktygens egna rapporter tas bort (och rapporterna raderas).

**Begränsning:** fritext som inte ligger i de insamlade kolumnerna (taggvärden, namn kortare än 4 tecken) byts inte ut. Läs igenom rapporten innan den delas. Det finns ingen nyckel som kopplar alias till riktiga namn; kör verktygen igen om du behöver slå upp något.

Med `-ReportOnly -Anonymize -Period 2026-10` byggs den anonymiserade rapporten av resultatet från en tidigare körning i `<resultatmapp>\2026-10\`. Den mappen lämnas som den är (den innehåller fortfarande riktiga namn): dela bara `-anonym`-mappen och dess zip.

## Behörigheter

Kontot som loggar in behöver:

| Roll | Scope | Behövs för |
|---|---|---|
| Reader | Tenant Root Group | Governance Visualizer, azqr, uppföljningen (larm, roller, PIM, aktivitetslogg, backup, policyefterlevnad) |
| Security Reader | Tenant Root Group | Defender-rekommendationer och Secure Score |
| Cost Management Reader | Tenant Root Group | Kostnad de senaste 12 månaderna |
| Global Reader | Microsoft Entra ID | Maester |

**Rollerna kontrolleras direkt efter inloggningen (steg 3), innan något mer hämtas.** Saknas en roll visar scriptet vilka kommandon som lägger till den och frågar om du vill fortsätta ändå. Standardsvaret är nej, och då avslutas körningen med instruktionen. Global Administrator i Entra ID ger inte automatiskt Azure-roller: se avsnittet "Ge dig själv läsrätt på tenant root" nedan.

Har kontot bara åtkomst till en subscription faller Governance Visualizer på behörighetskontrollen, eftersom verktyget måste kunna läsa management group på tenant root. De andra stegen körs ändå.

**Om rollen Reader:** Governance Visualizer kontrollerar bara att management group går att läsa, så vilken roll som ger läsrätten spelar ingen roll (även User Access Administrator räcker tekniskt). Reader rekommenderas eftersom den ger minst rättigheter. Har kontot fler roller än Reader skriver verktyget en "least privilege"-rekommendation; scriptet låter inte den pausa körningen. Rollen **Management Group Reader** är något annat än **Reader**: den ger bara läsrätt på gruppstrukturen, inte på resurserna.

**Kontrollera scopet:** rollerna ska ligga på **Tenant Root Group** (Management groups > Tenant Root Group > Access control (IAM) > Role assignments), inte på en prenumeration eller resursgrupp.

## Steg

1. **Förberedelser**: tenant-ID, resultatmappar, loggfil.
2. **Förkontroll**: kontrollerar verktyg, nätverk (GitHub, PowerShell Gallery, inloggning, Azure, Graph), diskutrymme och om frågor kan besvaras, innan något hämtas. Saknas något visas det tydligt och du väljer om du vill fortsätta ändå.
3. **Azure CLI, inloggning och rollkontroll**: installerar Azure CLI om det saknas, loggar in och kontrollerar kontots roller (Azure och Entra). Saknas roller får du instruktionen och väljer att avsluta eller fortsätta.
4. **Beroenden**: hämtar det som saknas, i **fasta, testade versioner**. PowerShell 7.4 eller senare och azqr via winget (azqr annars direkt från GitHub), Azure CLI via winget eller, om winget saknas, som signerad installationsfil (MSI) direkt från Microsoft (kräver administratörsgodkännande), Governance Visualizer som zip från GitHub och moduler från PowerShell Gallery till `<resultatmapp>\_modules`. Zip-filerna kontrolleras mot SHA256-kontrollsummor, och en ändrad fil stoppar körningen (se `-AllowUnverified`). En modul som redan finns på datorn i en godkänd version används som den är, även om den är nyare än den testade (Az.Accounts 5.5.3 eller senare, AzAPICall 1.2.4 eller senare, Maester 3.x; Maester 2.x, som är en annan testmotor, och en framtida 4.x används inte); `run-summary.json` i resultatmappen visar vilka versioner som kördes.
5. **Inloggning**: Az PowerShell och valfritt Microsoft Graph. Därefter kontrolleras om kontot kan läsa management group som Governance Visualizer startar på.
6. **Governance Visualizer**
7. **azqr**
8. **Maester** 3: testerna följer med modulen (ingen testmapp hämtas och Pester behövs inte). Körningen har en egen konfiguration, så en `maester-config.json` på datorn ändrar den inte.
9. **Defender, kostnad och struktur**: hämtar även managementgruppsträdet och nätverket (virtuella nät, peerings, brandväggar och gateways) via Azure Resource Graph, read-only, till rapportsidan Struktur. Defender och kostnad: hämtar automatiskt Defender-planer, Secure Score (även per kontroll), Defender-rekommendationer och kostnad per månad för de senaste 12 månaderna, via Azure Resource Manager (read-only). Sparas som CSV i `portal\`. Det som tidigare var manuella exporter från portalen. Därefter **uppföljningen** (se Månadsvis uppföljning ovan), som sparas i `followup\`.
10. **HTML-rapport**

## Flaggor

| Flagga | Betydelse |
|---|---|
| `-TenantId <guid>` | Hoppar över tenant-frågan |
| `-ManagementGroupId <id>` | Kör Governance Visualizer mot annan management group än tenant root |
| `-SkipGovViz` / `-SkipAzqr` / `-SkipMaester` / `-SkipPortal` | Hoppa över ett verktyg (`-SkipPortal` = Defender, kostnad och struktur) |
| `-DeviceLogin` | Inloggning med kod istället för webbläsarfönster |
| `-NoInstall` | Hämta och installera ingenting |
| `-Offline` | Ladda inte ner något, använd bara `tools\` (se nedan) |
| `-ReportOnly` | Bygg bara om HTML-rapporten från befintliga resultat |
| `-ReportLanguage <kod>` | Språk för rapportens text (`sv`, `en`); standard: `language` i `branding\theme.json`, annars `en` |
| `-Yes` | Svara ja på alla "fortsätta ändå?"-frågor (för automatiska körningar) |
| `-MaxPortalSubscriptions <n>` | Högst så många aktiva prenumerationer hämtas Defender- och kostnadsdata för (standard 25) |
| `-ConfigFile <sökväg>` | Konfigurationsfil för uppföljningen (standard: `rapportkit.config.json` bredvid scriptet, om den finns) |
| `-SkipFollowUp` | Hoppa över uppföljningen i steg 9 |
| `-OutputRoot <mapp>` | Resultatmapp. Anges den inte frågar scriptet |
| `-Period <namn>` | Namn på undermappen för körningen (standard: innevarande månad, `yyyy-MM`) |
| `-Anonymize` | Anonymiserad körning: bara en anonymiserad rapport sparas (i `<år-månad>-anonym\` och en zip); den vanliga rapporten, verktygens egna rapporter och loggarna raderas. Utan flaggan frågar scriptet i början |
| `-HidePersonalData` | Dölj namn och e-postadresser i Governance Visualizers rapport (Maesters rapport kan ändå innehålla namn) |
| `-KeepLogin` | Logga inte ut från sessioner som scriptet skapade |
| `-NoZip` | Skapa ingen zip av resultatet |
| `-NoEncrypt` | Kryptera inte zip-filen (som standard krypteras den med ett lösenord du anger i början) |
| `-ZipPassword <SecureString>` | Lösenord för zip-filen vid automatiska körningar (PowerShell 7) |
| `-Plain` | Rita ramar med ASCII-tecken (för konsoler som visar specialtecken fel) |
| `-LatestTools` | Använd senaste verktygsversioner istället för de testade, och hoppa över kontrollsummor |
| `-AllowUnverified` | Fortsätt trots att en kontrollsumma inte stämmer. Använd bara efter egen kontroll |

## Offline-bundle

Kan datorn som ska köra scriptet inte hämta saker själv: kör `Build-Bundle.ps1` på en dator med internet. Det laddar ner de fasta versionerna till `tools\` (kontrollsummorna kontrolleras), och packar scriptet, verktygen, licenstexterna och README i `rapportkit-bundle.zip` med en `.sha256`-fil. Packa upp zippen på den andra datorn och kör `.\Run-Rapportkit.ps1 -Offline`.

```powershell
.\Build-Bundle.ps1                  # med installers (~250 MB)
.\Build-Bundle.ps1 -SkipInstallers  # utan PowerShell/Azure CLI
```

### Ge dig själv läsrätt på tenant root (görs av en Global Administrator)

1. Entra ID > Properties > **Access management for Azure resources** = Yes > Save. (Ger tillfälligt rollen User Access Administrator på scope `/`.) Logga ut och in igen.
2. Kör, med ett konto som nu har rätten:

```powershell
$me = az ad signed-in-user show --query id -o tsv
az role assignment create --assignee-object-id $me --assignee-principal-type User --role "Reader" --scope "/"
az role assignment create --assignee-object-id $me --assignee-principal-type User --role "Security Reader" --scope "/"
az role assignment create --assignee-object-id $me --assignee-principal-type User --role "Cost Management Reader" --scope "/"
```

3. Sätt **Access management for Azure resources** tillbaka till No.

## Om något går fel

Scriptet är byggt för att avbrott ska vara begripliga:

- **Ett verktyg misslyckas:** de andra körs ändå. Felet och vad du ska göra syns i sammanfattningen i konsolen och i statustabellen överst i `rapport.html`.
- **Scriptet kan inte fortsätta** (till exempel ingen inloggning eller ingen internetåtkomst): det skriver orsaken, vad du ska göra och exakt vilket kommando du kör om. Det som redan är installerat återanvänds.
- **Du avbryter (Ctrl+C) eller stänger fönstret:** kör bara scriptet igen. Inget har ändrats i Azure.
- **Nedladdningar kontrolleras:** filstorlek, att zip-filer är hela och att förväntade filer finns. Misslyckade nedladdningar försöks 3 gånger.
- **Resultatfiler kontrolleras** innan rapporten byggs. Oväntat format visas som varning i rapporten istället för att stoppa den.

Slutkod: `0` = allt gick bra, `2` = något verktyg misslyckades men rapport finns, `1` = körningen avbröts.

## Felsökning

| Problem | Åtgärd |
|---|---|
| `AuthorizationFailed` eller tomma resultat | Kontrollera att rollerna är aktiva (PIM) och tilldelade på rätt scope |
| Governance Visualizer: permission check FAILED, trots att du är Global Administrator | Global Administrator i Entra ID ger **inte** åtkomst till Azure-resurser. Höj åtkomsten tillfälligt: Entra ID > Properties > **Access management for Azure resources** = Yes. Tilldela sedan dig själv Reader (och Security Reader, Cost Management Reader) på scope `/`, och sätt reglaget tillbaka till No. Kommandon finns i avsnittet nedan |
| Windows Defender: "Unauthorized changes blocked" för `pwsh.exe` | Kontrollerad mappåtkomst (ransomware-skydd) blockerar skrivning till en skyddad mapp. Notifieringen anger mappen: öppna Windows Security > Virus & threat protection > Ransomware protection > Block history. Låt scriptet skriva till en mapp som inte är skyddad (`-OutputRoot C:\rapportkit`) eller tillåt `C:\Program Files\PowerShell\7\pwsh.exe` under "Allow an app through Controlled folder access". Hanteras säkerhetsinställningen av IT får de göra det |
| Governance Visualizer: `check FAILED` | Kontot kan inte läsa management group. Tilldela Reader på **Tenant Root Group** (kontrollera scopet), eller ange `-ManagementGroupId` |
| Governance Visualizer visar "LEAST PRIVILEGE ADVICE" | Informationsmeddelande: kontot har fler roller än Reader. Inget fel; scriptet låter den inte pausa körningen |
| Governance Visualizer stoppar på `classicAdministrators` (404) | Fixat: det pensionerade API:et hoppas över i den lokala kopian (klassiska administratörer rapporteras därför inte) |
| `Connect-Maester` kräver godkännande | En Global Administrator måste ge admin consent för Microsoft Graph Command Line Tools |
| Skript blockeras | `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass` i samma fönster. Styrs körpolicyn av grupprincip gäller inte Bypass; förkontrollen visar det |
| Inloggningen misslyckas med `AADSTS53003`, `AADSTS50076` m.fl. | Tenantens villkorsstyrda åtkomst (Conditional Access) stoppar inloggningen. Be IT tillåta apparna "Microsoft Azure CLI", "Azure PowerShell" och "Microsoft Graph Command Line Tools" för ditt konto, eller kör från en hanterad/kompatibel dator |
| Rollerna "saknas" fast du har dem via PIM | Aktivera rollerna först (Entra ID > Privileged Identity Management > My roles) och kör om |
| Nedladdningar misslyckas bakom företagsproxy | Scriptet skickar med Windows-inloggningen till proxyn. Hjälper det inte: kontrollera att github.com, objects.githubusercontent.com och www.powershellgallery.com släpps igenom, eller använd offline-bundlen (`Build-Bundle.ps1`) |
| Förkontrollen säger "begränsat läge" (AppLocker/WDAC) | Scriptet kan inte köras i Constrained Language Mode. Be IT om undantag, eller kör på en annan dator |
| `azqr går inte att köra` | Antivirus/EDR/AppLocker blockerar den nedladdade `azqr.exe`. Be IT tillåta den |

Skicka `rapportkit.log` (och vid behov `rapportkit-console.log`) från resultatmappen när du ber om hjälp. Loggarna innehåller inga lösenord eller tokens, men tenant-ID och namn på konton och resurser kan förekomma.

## Licens

MIT, se [LICENSE](LICENSE). Verktygen som scriptet hämtar har sina egna licenser, se [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Känt

- Governance Visualizer hämtas i en fast version (6.7.2) som scriptet är testat mot.
- Scriptet patchar den hämtade kopian av Governance Visualizer (den i `<resultatmapp>\Azure-Governance-Visualizer-6.7.2`, originalet på GitHub rörs inte) på tre ställen: ingen y/n-fråga om moduler, inga pauser på tangenttryckning, och det pensionerade classic administrators-API:et hoppas över. Patcharna är knutna till version 6.7.2 och kan sluta fungera om verktyget ändras; scriptet varnar om en patch inte kunde tillämpas.
- Governance Visualizer körs med `-NoPIMEligibility` (kräver servicekonto) och `-NoALZPolicyVersionChecker` (kräver git och GitHub).
- Resultatmapparna innehåller konfidentiell information. De ligger utanför repot och ska aldrig checkas in.
- Defender-rekommendationer hämtas från Azures API, som kan returnera en ofullständig lista. Därför hämtas även Secure Score per kontroll, och scriptet varnar när de inte stämmer överens.
- Arkitektur: [`docs/architecture.md`](docs/architecture.md) beskriver produkten på hög nivå (på engelska): delar, körflöde, data, säkerhet och viktiga beslut.
- Utveckling: `tests\` innehåller enhetstester (Pester) och `.github\workflows\ci.yml` kör syntaxkontroll i PowerShell 5.1 och 7, statisk analys, testerna, samt en kontroll varje vecka att de pinnade kontrollsummorna fortfarande stämmer uppströms. Testerna kontrollerar också att alla språkpaket i `lang\` har samma nycklar och platshållare.
