# Where Is My Space?

Analizzatore di spazio disco offline per Windows 11 x64. La Release **0.6.2** aggiunge l’avanzamento del Cestino e l’ordinamento delle colonne in **Esplora**. La scansione legge i metadati e lascia intatti i file analizzati.

![Lo stesso progetto selezionato nell’elenco e nella treemap](docs/treemap-m2.jpg)

<details>
<summary>Esempio di hard link su NTFS</summary>

![Percorso a cui sono attribuiti i byte e alias rilevato nella scansione](docs/hard-link-m2.jpg)

</details>

## Avvio

Estrai il pacchetto portatile per intero e avvia **where_is_my_space.exe**. Conserva le DLL e la cartella **data/** accanto all’eseguibile.

1. Scegli **Analizza** su un’unità o usa **Scegli cartella**. Le prime voci sono consultabili mentre prosegue la scansione.
2. Seleziona una voce nell’elenco o sulla mappa. Fai doppio clic per entrare in una cartella. Con la tastiera usa Tab, Su/Giù, Invio o Destra e **Alt+Sinistra** per risalire. A finestra stretta usa **Elenco** e **Mappa**. **Altri** porta alle voci raggruppate nell’elenco, incluse quelle a zero byte.
3. Usa **Apri posizione** per selezionare la voce in Esplora file. **Copia percorso** o **Ctrl+C** dall’elenco copia il percorso completo negli appunti, pronto da incollare nella barra di Esplora file. Su un hard link, il pulsante con l’icona della catena mostra gli alias rilevati e il percorso a cui sono attribuiti i byte.
4. **Copertura** riepiloga accessi negati, esclusioni ed errori. **Annulla** ferma la scansione e lascia consultabili i risultati parziali della sessione. Da **Unità → Apri risultato** puoi riaprire l’ultima scansione valida salvata.
5. Seleziona file e cartelle con le caselle o **Ctrl+clic**. **Maiusc+clic** seleziona un intervallo nella pagina e **Ctrl+A** aggiunge la pagina alla selezione. La selezione resta attiva passando alle altre pagine della stessa cartella. Usa **Sposta nel Cestino** o **Canc** per una sola conferma nell’app. Le verifiche sui dischi fissi NTFS proteggono i percorsi di sistema e l’indice e segnalano gli elementi saltati. **Apri Cestino** consente di ripristinarli in Esplora file. **Ripeti scansione** aggiorna l’elenco, le dimensioni e la mappa. Gli elementi nel Cestino continuano a occupare spazio.
6. Durante lo spostamento nel Cestino, la barra in alto mostra l’elemento in lavorazione, il totale elaborato, gli elementi spostati e quelli saltati. Ogni cartella selezionata conta come un elemento.
7. Clicca **Nome**, **Su disco** o **Logica**, **% del padre** oppure **Ultima modifica** per ordinare tutta la cartella. Un secondo clic inverte la direzione. Nelle finestre strette, il menu **Ordina elenco** include anche le colonne nascoste.

## Riapertura e controllo delle modifiche

All’avvio l’app riapre l’ultima cartella consultata dall’indice SQLite. Se quel risultato è stato rimosso dallo storico, apre il più recente disponibile.

- Su NTFS, l’ultima scansione valida del perimetro viene aggiornata in background. Il journal identifica le cartelle interessate e gli alias degli hard link. L’app rilegge le voci di quelle cartelle e i rami nuovi o spostati, riattribuisce i byte degli hard link e ricalcola i totali degli antenati. [Journal NTFS](https://learn.microsoft.com/windows/win32/fileio/change-journals)
- Serve una prima scansione completa con la versione 0.6.0 o successiva. L’app conserva i record USN già letti per poterli riusare in un tentativo successivo. Se NTFS ha già rimosso parte del journal, l’app può salvare un aggiornamento parziale basato sui record conservati e indica la lacuna in **Esplora** e **Crescita**. **Rianalizza perimetro** crea un nuovo punto di partenza. La copia temporanea dell’indice richiede spazio sul disco che ospita l’archivio.
- In presenza di modifiche viene salvato un nuovo risultato, confrontabile con il precedente in **Crescita**. Quando il journal non rivela differenze pertinenti, viene salvata la posizione verificata senza creare un risultato aggiuntivo.
- Sugli archivi precedenti e sulle unità prive di aggiornamento incrementale, il controllo rapido confronta i metadati del ramo aperto entro il limite di 16 cartelle e 600 voci.

## Storico, crescita e suggerimenti

- In **Crescita**, seleziona un perimetro e apri una scansione facendo clic sulla data. Dopo una seconda scansione dello stesso perimetro, esplora le variazioni per cartella. Puoi ordinare per aumento o per entità della variazione. La metrica **Su disco** è disponibile quando entrambe le scansioni supportano l’allocazione. Se una cartella è illeggibile, l’app indica **Dati mancanti**. Le rinomine vengono riconosciute nella stessa cartella quando l’identità NTFS è univoca in entrambi gli indici.
- In **Da esaminare**, filtra per perimetro, progetto, categoria, dimensione minima o giorni dall’ultima modifica. I suggerimenti comprendono output .NET, Flutter e CMake, cache gestite, pesi AI e checkpoint. L’anteprima mostra percorso, dimensione logica, data e motivo. Le cache con dati condivisi indicano il gestore o lo strumento da usare.
- Da **Unità → Cartelle e indice** puoi configurare esclusioni, percorsi degli esperimenti AI per riconoscere i log e una destinazione per i nuovi indici. Una variazione delle esclusioni nel perimetro apre un nuovo gruppo di confronto. Il perimetro è associato all’identità del volume e al percorso relativo, così lo storico segue un disco a cui Windows assegna una nuova lettera.

## Metriche e indice

- **Dimensione logica** indica la lunghezza dei file. **Dimensione su disco** mostra l’allocazione rilevata per i dati dei file. L’area dei rettangoli rappresenta i byte e la mappa usa la stessa metrica dell’elenco. Quando l’allocazione manca anche per un solo file censito, tutta la vista passa alla metrica logica e mostra la copertura della misura.
- Su NTFS il motore legge dimensione e identità in lotti con *FileIdExtdDirectoryInfo*. Per file sparsi e compressi usa l’allocazione riferita da Windows. Il driver o filesystem privo di quei metadati usa l’enumeratore di compatibilità. I punti di reparse, i mount point, i collegamenti simbolici e i placeholder riconosciuti come cloud o offline vengono esclusi. [Enumerazione Win32 con identità e allocazione](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_extd_dir_info)
- Per un hard link la vista logica conta ogni percorso. La vista su disco attribuisce l’allocazione al primo percorso in ordine lessicografico (confronto ordinale) fra quelli misurati nella radice analizzata. Gli altri percorsi restano consultabili come alias a zero byte attribuiti. Possono esistere ulteriori alias fuori dal perimetro.
- Per un intero volume, quando la metrica su disco è disponibile, l’app mostra l’eventuale spazio occupato riferito da Windows che resta fuori dall’allocazione censita. Permessi, metadati del filesystem e aree escluse possono contribuire alla differenza. I risultati riflettono il filesystem durante la scansione.
- Catalogo e impostazioni si trovano in **%LOCALAPPDATA%\WhereIsMySpace\index** per impostazione predefinita. L’app conserva le ultime due scansioni valide per perimetro e configurazione delle esclusioni, inclusi i risultati con lacune dichiarate. Una scansione annullata o interrotta lascia disponibile lo storico precedente. All’avvio di una scansione l’app stima lo spazio del nuovo indice a partire dall’ultimo risultato comparabile e richiede almeno 128 MiB liberi. Le scansioni più grandi possono richiedere altro spazio.

## Build Windows x64

Usa Flutter stable **3.47.2** (Dart **3.13.2**) e Visual Studio con il workload **Sviluppo desktop con C++**. [Configurazione Flutter su Windows](https://docs.flutter.dev/platform-integration/windows/setup)

~~~powershell
flutter doctor -v
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool hook
flutter analyze --no-pub lib test tool hook
flutter test --no-pub
flutter build windows --release
~~~

La build si trova in **build/windows/x64/runner/Release/**. Per ricreare il pacchetto portatile comprimi l’intera cartella, incluse le DLL di SQLite, Win32, Cestino e runtime. GitHub Actions usa [.flutter-version](.flutter-version) e prepara l’artefatto **Where-Is-My-Space-Windows-x64**. Durante lo sviluppo puoi avviare il progetto con **flutter run -d windows**.

## Collaudo NTFS 0.6

Windows 11 x64, utente standard, SSD USB SanDisk Extreme 55DD da 1 TB. Il volume NTFS F: misurava 999.794.360.320 byte. Il motore compilato AOT ha analizzato un corpus sintetico di 99.311 file e 663 sottocartelle. Dopo la prima scansione la prova ha aggiunto un file da 2 GiB, modificato un file, spostato un file tra due cartelle e rimosso un file.

| Operazione | Durata | Voci rilette |
| --- | ---: | ---: |
| Scansione completa iniziale | 1,535 s | 99.974 |
| Aggiornamento incrementale | 0,188 s | 750 in 5 cartelle |
| Scansione completa di controllo | 1,126 s | 99.974 |

L’aggiornamento incrementale e la scansione completa di controllo hanno restituito 2.148.675.394 byte logici e 2.149.072.632 byte su disco. La prova incrementale include la copia SQLite, l’aggiornamento dell’indice e la pubblicazione nello storico. Le misure sono state eseguite nell’ordine riportato, a cache e carico non controllati.

In una seconda prova, la Release portatile estratta ha rilevato all’avvio un ulteriore nuovo file. Ha salvato il nuovo risultato in circa 1,92 s dal lancio e riletto 151 voci in una cartella. Il risultato precedente è rimasto disponibile.

Con la Release 0.6.1 portatile è stato riaperto l’indice di tutto C:, che conteneva 3.340.946 voci. Il nuovo snapshot è stato salvato 25,2 s dopo il lancio, dopo aver riletto 39.904 voci in 932 cartelle. Il file di prova da 65.536 byte compare nel nuovo snapshot e l’archivio precedente conserva lo stesso SHA-256. Questo collaudo ha riusato un tratto del journal USN acquisito prima della rotazione. Il nuovo snapshot segnala come lacuna l’intervallo successivo che Windows aveva già rimosso.

## Collaudo M3

Il test NTFS crea un progetto .NET, esegue la prima scansione e aggiunge **NewBuild.dll** da **2.147.483.648 byte** in **bin/Release**. La seconda scansione rileva **+2 GiB** sia nella metrica logica sia nella metrica su disco, dal progetto fino al file. I suggerimenti riconoscono l’output e lasciano fuori dagli output di build una cartella **Archivio/build** che contiene documenti. I test verificano anche la migrazione dal catalogo M2, il cambio lettera simulato, le lacune, le rinomine univoche e la classificazione delle cache gestite.

Il collaudo dello ZIP estratto su Windows 11 x64 ripete il confronto nella vista **Crescita** e verifica l’anteprima .NET in **Da esaminare**.

## Collaudo e benchmark M2

I test Windows verificano su NTFS file normali, sparsi da 5 GiB e compressi. La fixture contiene due hard link interni e un terzo esterno alla radice. I test controllano l’attribuzione deterministica, la vista logica, la navigazione a pagine, la riapertura SQLite, l’annullamento, i percorsi scomparsi e una junction ciclica. Il test d’interfaccia controlla selezione condivisa e accesso ad **Altri** in finestra stretta.

Il benchmark confronta l’enumeratore Dart con l’enumerazione Win32 sullo stesso corpus e usa lo stesso indice SQLite in entrambi i casi. L’opzione **--find** consente anche di misurare l’enumeratore Win32 di compatibilità. Esegui ogni misura in un processo distinto per ottenere il picco RAM per prova.

~~~powershell
New-Item -ItemType Directory -Force build | Out-Null
./tool/new-scan-fixture.ps1 -Destination build/fixture-m2 -SmallFiles 1000000
flutter build windows --release
dart build cli --target tool/scan_benchmark.dart --output build/benchmark
$scope = (Resolve-Path build/fixture-m2).Path
$probe = './build/benchmark/bundle/bin/scan_benchmark.exe'
& $probe --windows $scope
& $probe --dart $scope
& $probe --find $scope
~~~

Il benchmark registra i primi risultati, una richiesta di navigazione durante la scansione, il p95 di 40 richieste a indice pronto, i tempi, la copertura dell’allocazione, il picco di memoria del processo e la dimensione dell’indice con gli eventuali file WAL e SHM. Le latenze del benchmark precedono il rendering Flutter.

### Risultati sullo stesso corpus NTFS

Windows 11 x64, SSD NVMe interno SK hynix HFS001TEJ9X162N. Il corpus comprendeva **1.000.008 file e 12.008 cartelle**. Tutti i motori hanno restituito **9.185.018.432 byte logici**. Le prove sono state eseguite nell’ordine riportato, a cache e carico non controllati.

| Motore | Durata | Primi risultati | Query figli p95 | Picco RAM | Indice finale |
| --- | ---: | ---: | ---: | ---: | ---: |
| Win32 a lotti con allocazione e identità | 53,13 s | 114 ms | 1,90 ms | 38 MiB | 161,5 MiB |
| Dart di riferimento con verifica degli attributi Windows | 512,83 s | 117 ms | 1,26 ms | 45 MiB | 112,1 MiB |
| Win32 Find di compatibilità | 11,18 s | 83 ms | 3,24 ms | 38 MiB | 112,1 MiB |
| Win32 a lotti, rilettura dopo le altre prove | 36,85 s | 93 ms | 1,32 ms | 38 MiB | 161,5 MiB |

Il motore Win32 a lotti ha misurato l’allocazione di tutti i file del corpus e ha attribuito **8.000.000 byte su disco**. L’indice completo di identità occupava circa 49 MiB aggiuntivi rispetto a quello logico. Il massimo campionato per indice, WAL e SHM durante la prima prova Win32 è stato circa 180 MiB.

Il collaudo del pacchetto estratto su Windows 11 x64 ha completato la scansione di 1.012.016 voci nell’app in 1 min 06 s, a cache non controllata e con il benchmark Dart in corso. Il picco di memoria del processo grafico è stato circa 324 MiB. Durante la scansione è stato possibile entrare in una sottocartella e l’indice completo è stato riaperto nel pacchetto dopo il riavvio.

L’installer, il collaudo di exFAT e lo scollegamento fisico durante una scansione rimangono nella matrice di prova. [Piano di implementazione](PIANO_IMPLEMENTAZIONE_DISCO.md)
