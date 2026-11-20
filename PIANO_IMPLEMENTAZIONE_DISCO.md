# Analizzatore di spazio disco in Flutter

Piano di implementazione per Codex · Prima release Windows x64 · Nome di lavoro: DiskScope

## 1. Risultato atteso

L’utente collega il disco esterno, sceglie quello interno o quello USB e vede quali cartelle stanno occupando spazio. Può entrare in una cartella mentre la scansione prosegue, individuare il singolo file responsabile e aprirne la posizione. Dopo qualche giorno può rispondere a una seconda domanda: «Da dove arrivano i 40 GB che ieri avevo liberi?». Se riconosce una vecchia build, può controllarne il contenuto e spostarla nel Cestino.

La prima prova gira su Windows 11 x64 con utente standard. Il collaudo copre un volume interno NTFS e un disco esterno, includendo exFAT nella matrice di test. Flutter condivide l’interfaccia, i criteri di classificazione e il confronto storico. Ogni sistema ha un adattatore per enumerazione, identità dei volumi, spazio allocato e Cestino. L’app funziona offline. Per riconoscere le build bastano regole locali e verificabili.

## 2. Esperienza desktop

| Vista | Cosa vede l’utente | Interazione principale |
|---|---|---|
| Unità | Nome, lettera o punto di mount, capacità, spazio libero attuale, data dell’ultima scansione e stato della connessione. Un disco scollegato conserva lo storico. | «Analizza» sul volume oppure «Scegli cartella». |
| Esplora | Percorso navigabile in alto. Tabella ad albero ordinata per dimensione con barre orizzontali, byte, percentuale del padre e ultima modifica. A destra una treemap della stessa cartella. | Clic per selezionare in entrambe le viste, doppio clic per entrare, Alt+Sinistra per tornare. «Apri posizione» seleziona il file in Esplora file. |
| Crescita | Intervallo fra due scansioni, variazione netta per cartella, file nuovi, aumentati, ridotti o scomparsi. | Ordina per aumento assoluto e apri la cartella che spiega la variazione. Alla prima scansione mostra quando sarà disponibile il confronto. |
| Da esaminare | Build e cache riconosciute, file grandi, pesi di modelli e checkpoint. Ogni riga espone percorso, dimensione, data e motivo della segnalazione. | Filtra per volume, progetto, categoria, età e soglia. Seleziona manualmente e apri l’anteprima. |

Usare Material 3 con tema di sistema, spaziatura regolare, cifre tabulari e contrasto leggibile. Una tinta identifica la categoria nella mappa, il contorno identifica la selezione, segno e valore numerico rendono leggibile la crescita anche senza colore. A finestra stretta alternare “Elenco” e “Mappa”. La tabella deve permettere l’intero percorso da tastiera. All’avvio non presentare quattro grafici vuoti: mostrare i dischi e l’azione primaria.

Nella treemap l’area rappresenta i byte della metrica scelta. Disegnare solo il livello visibile, raggruppare i rettangoli troppo piccoli in «Altri» e renderli consultabili nella lista. Durante la scansione aggiornare la mappa a intervalli, conservare selezione e posizione di scorrimento, segnalare «parziale» sulle cartelle ancora aperte. Mostrare elementi esaminati, byte censiti e tempo trascorso. La percentuale di avanzamento richiede un denominatore noto.

## 3. Architettura proposta

| Componente | Responsabilità e contratto |
|---|---|
| Applicazione Flutter | Viste, filtri, navigazione e stato selezionato. Interroga figli e classifiche a pagine. Riceve aggiornamenti aggregati a circa 4 Hz. Non conserva un widget o un oggetto UI per ogni file. |
| Coordinatore Dart | Assegna uno scan ID, gestisce annullamento e scollegamento, applica gli eventi del solo scan attivo. Stati: in corso, completato, completato con lacune, annullato, interrotto. |
| Scanner | Contratto comune: elenca volumi, avvia una scansione di volume/cartella, produce lotti e problemi di accesso, accetta annullamento. Un backend Dart in isolate serve da riferimento misurabile. Per Windows confrontarlo presto con un backend C++/Win32 tramite FFI a lotti. |
| Indice SQLite locale | Un writer in background, transazioni a lotti, query indicizzate per padre, dimensione e scansione. Conserva snapshot e rende consultabili i primi risultati durante la lettura. |
| Servizi desktop | Identità e spazio libero del volume, scelta cartella, apertura nel file manager e Cestino. Espongono capacità per singolo volume ed esiti per singolo elemento. |

Organizzare il codice per funzionalità in `lib/features/{volumes,explore,growth,review}`. Tenere contratti e aggregazione in `lib/core/`, persistenza in `lib/storage/`. Collocare il codice Win32 in un plugin locale con API distinta dall’interfaccia. Per il primo backend POSIX riusare lo scanner di riferimento e misurarlo prima di aggiungere altro C++.

### Percorso critico della scansione

1. Leggere solo metadati. Enumerare le directory con una coda iterativa e profondità di lavoro limitata, senza aprire il contenuto dei file. Provare su Windows l’enumerazione di directory a lotti con `GetFileInformationByHandleEx` e `FileIdExtdDirectoryInfo` dove supportati. Prevedere un percorso di compatibilità per filesystem e driver che rifiutano quella classe.
2. Restituire nome relativo, padre, tipo, byte logici, allocazione se disponibile, ultima modifica, attributi e identità se disponibile. Usare interi a 64 bit per dimensioni e somme. Ridurre le aperture per singolo file. Misurare il costo delle informazioni aggiuntive prima di abilitarle su milioni di voci.
3. Aggregare i byte lungo la gerarchia con somme incrementali a lotti o finalizzazione dal basso. Contare ogni contributo una volta sola. Accodare una quantità limitata di lotti e rallentare il produttore quando SQLite è in ritardo. Partire da un enumeratore per disco meccanico e misurare prima di aumentare la concorrenza.
4. Restare sul volume e sotto la radice scelta. Non seguire junction, symlink e mount point nella prima versione. Identificare i placeholder cloud e saltare l’approfondimento che richiederebbe download. Registrare accessi negati, elementi scomparsi e percorsi esclusi. Mostrare la copertura anche quando solo una sottocartella è illeggibile.
5. Il secondo avvio riapre subito l’ultimo risultato datato. «Aggiorna cartella» verifica il sottoalbero richiesto e aggiorna gli antenati in modo atomico. La versione iniziale acquisisce una nuova scansione completa per confronti completi. Un aggiornamento di una cartella conserva il proprio perimetro e timestamp. Valutare MFT/USN solo dopo benchmark e come ottimizzazione NTFS separata.

### Cosa significano i numeri

| Misura | Regola |
|---|---|
| Dimensione logica | Lunghezza del contenuto. Utile per vedere, ad esempio, la capacità apparente di un disco virtuale sparso. |
| Dimensione su disco | Allocazione riferita dal filesystem. Usarla per la mappa quando disponibile e verificata. Se manca su una parte del volume, mostrare la copertura e passare esplicitamente l’intera vista alla metrica logica, oppure offrire la sola quota misurata. Mai sommare le due metriche nella stessa classifica. |
| Hard link | Con identità disponibile, raggruppare per volume e ID del file. Nella vista allocata attribuire i byte a un solo percorso con regola deterministica, marcare gli altri come collegamenti e permettere di vedere gli alias. Non promettere recupero se rimangono altri link, anche esterni alla radice analizzata. |
| Uso complessivo | Leggere libero e totale dal sistema operativo. Per una scansione dell’intero volume, mostrare l’eventuale differenza rispetto all’allocazione attribuita come spazio non spiegato, con indicazioni su permessi, metadati e limiti della misura. Una scansione di cartella mostra solo il proprio totale. |
| Spazio recuperato | Registrare elementi spostati e byte selezionati. Rileggere lo spazio libero dal sistema. Sullo stesso volume i file nel Cestino continuano normalmente a occupare spazio. «Apri Cestino» permette all’utente di ripristinarli o svuotarlo dal sistema. |

## 4. Storico utile con poco spazio libero

Conservare inizialmente gli ultimi due snapshot completi confrontabili per volume e radice. Database in una directory dati utente, esclusa dalla scansione dell’app. Salvare per nodo il solo nome e l’ID del padre. Indicizzare le query effettive e tracciare anche byte occupati da database, indici, file temporanei e WAL. Definire il budget di spazio dalle misure su 1 milione di elementi. Prima di una nuova scansione verificare il margine per scrittura e commit. Se manca spazio, offrire una cartella indice su un altro disco o una scansione senza storico limitata a totali per directory e top file. L’ultimo snapshot valido deve restare leggibile dopo un errore di scrittura.

Il confronto richiede stessa identità del volume, radice, metrica e regole di esclusione compatibili. Un cambio di lettera del disco USB non crea un nuovo disco. Se l’identità è ambigua, chiedere quale storico associare. Confrontare i percorsi relativi, rilevare rinomine solo se l’identità è affidabile. Un sottoalbero diventato illeggibile è «dati mancanti». Una scansione annullata o di un disco scollegato non sostituisce la baseline. La tabella Crescita consente di passare dall’aumento netto del padre ai figli responsabili senza sommare più volte padre e figli.

## 5. Regole mirate a build e lavoro con l’AI

| Candidato | Indizi richiesti | Azione presentata |
|---|---|---|
| .NET / WPF | `bin/Debug`, `bin/Release` o `obj` associati a un progetto con `.csproj`, con struttura di output coerente. | «Output di compilazione», dimensione e data del discendente modificato più di recente. Aprire la cartella prima della selezione. |
| Flutter / CMake | `build/` con `pubspec.yaml` del progetto oppure output con `CMakeCache.txt` e `CMakeFiles/`. | Raggruppare per progetto, compresi worktree e copie di prova. La semplice presenza del nome `build` è insufficiente. |
| Esperimenti AI | Directory di esperimenti indicata dall’utente, checkpoint numerati, log, vecchi export ONNX, file GGUF o safetensors. | Mostrare dimensione e ultima modifica. Distinguere un checkpoint potenzialmente unico da un file riscaricabile. Nessuna preselezione. |
| Cache gestite e dischi virtuali | Percorsi noti di cache di modelli, package manager, Docker o WSL. | Identificare il proprietario e offrire «Apri posizione» o indicazioni per lo strumento ufficiale. Bloccare la pulizia generica dei singoli blob condivisi e dei dischi virtuali gestiti. |
| File grandi o vecchi | Soglie modificabili, ad esempio oltre 1 GiB o ultima modifica oltre 90 giorni. | Filtro esplorativo con percorso completo. La data descrive la modifica, non dimostra l’ultimo utilizzo o la riproducibilità. |

La vista mostra il motivo preciso della regola e il nome del progetto. Le regole classificano i metadati già raccolti. L’utente può escludere una cartella propria, per esempio l’archivio dei modelli addestrati. Le esclusioni vanno registrate nello snapshot.

## 6. Pulizia da progettare come flusso autonomo

1. Dall’albero, dalla mappa o dai candidati, aggiungere elementi a una selezione inizialmente vuota. Nell’anteprima mostrare percorso completo, volume, dimensioni, contenuto della cartella e stato di copertura. Collassare selezioni padre/figlio e indicare esplicitamente che la cartella viene spostata interamente.
2. Bloccare radici di volume, directory di sistema protette, Cestino e indice dell’app. Un candidato suggerito con contenuto non verificato richiede una nuova scansione prima della pulizia. Rivalidare volume, identità disponibile, percorso, attributi e modifiche rilevanti immediatamente prima dell’operazione, compresi gli antenati sostituiti da junction. Se il contenuto è cambiato, rigenerare l’anteprima.
3. Su Windows usare il Cestino della Shell con `IFileOperation`, `FOFX_RECYCLEONDELETE` ed esito per elemento. Verificare in uno spike il comportamento con Cestino disabilitato, quota superata, file molto grande e supporto removibile. Abilitare il comando solo nei casi in cui l’adattatore offre uno spostamento recuperabile. In caso dubbio restano disponibili esplorazione e apertura nel file manager. Nessun fallback a cancellazione permanente.
4. Gestire file bloccato, errore parziale, annullamento e rimozione del disco. Registrare successi, elementi saltati ed errori separatamente. Un nuovo tentativo riguarda solo quelli ancora presenti e nuovamente convalidati. Aggiornare i rami coinvolti, rileggere lo spazio libero e offrire «Apri Cestino». Non svuotare il Cestino dall’app nell’MVP.

## 7. Sequenza di implementazione

Ogni milestone deve lasciare un’app avviabile. La prima consegna da provare sul PC è **M1**. La prima versione utilizzabile per pulire davvero è **M4**.

| Milestone | Lavoro da consegnare | Criterio di uscita |
|---|---|---|
| M0 · Base | Creare progetto Flutter desktop, fissare la versione stable usata, configurare analisi statica e CI Windows. Modello dei nodi e fixture con due cartelle e totali attesi. | Build Windows x64 avviabile. Il test verifica il totale di radice e figli, compreso un file oltre 4 GiB simulato. |
| M1 · Prima prova Windows | Scelta unità/cartella, lettura metadati in background, classifica di file e cartelle con drill-down, «Apri posizione», progressi, annullamento, accessi negati. Produrre build Release e primi benchmark. | L’utente trova dal volume la build più pesante mentre lo scanner lavora. Almeno una prova reale su interno e USB. I tempi non verificati restano indicati come tali. |
| M2 · Visualizzazione e motore | Confrontare scanner Dart e Win32 sullo stesso corpus. Integrare allocazione e identità dove supportate, treemap sincronizzata, navigazione da tastiera, query a pagine e indice locale. | Totali coerenti sulle fixture, link senza cicli, UI reattiva sul corpus grande. Documentare il costo in tempo e memoria della precisione aggiuntiva. |
| M3 · Crescita e suggerimenti | Snapshot consistenti, confronto e regole .NET, Flutter/CMake e AI. Gestire storico iniziale, cambio lettera, disco assente e indice pieno. | Fra due scansioni con una nuova build da 2 GiB la crescita è +2 GiB nel progetto corretto. Una vecchia cartella chiamata build piena di documenti non viene classificata dal solo nome. |
| M4 · Cestino e distribuzione Windows | Anteprima, adattatore Shell, risultati parziali, rilettura dello spazio. Impacchettare la directory Release completa in uno ZIP per la prova e generare un installer utente, per esempio con Inno Setup. | Installazione, avvio e disinstallazione su Windows pulito senza Flutter o Visual Studio. Ripristino dal Cestino di una fixture e rifiuto verificato sui volumi privi di recupero. |
| M5 · macOS e Linux | Compilare sui rispettivi runner. macOS: volumi, permessi, Finder, Cestino con Foundation, pacchetto .app in DMG. Linux: volumi/mount, file manager, Cestino con GIO e primo pacchetto .deb su Ubuntu LTS. | Per ciascuna piattaforma: installazione su macchina pulita, scansione, confronto, cancellazione recuperabile dove supportata e prova su disco esterno. Verificare architetture e versioni effettivamente testate prima di dichiararle supportate. |

## 8. Benchmark e collaudo

La capacità di 1 TB da sola non determina il tempo di scansione. Un disco con milioni di file piccoli è una prova diversa da un disco pieno di video. Misurare in **Release**, riportando modello disco, HDD/SSD, interfaccia USB, filesystem, numero di file e cartelle, byte totali e stato della cache del sistema. Confrontare prima lettura e ripetizione immediata. Una prima esecuzione su cache non controllata va etichettata come tale.

| Prova | Misure o risultato atteso |
|---|---|
| 100 mila e 1 milione di voci con molte build piccole | Tempo al primo risultato navigabile, durata totale, elementi/s, picco RAM e spazio indice. Target iniziali sulla macchina di riferimento: primo risultato entro 2 s su SSD, query dei figli p95 sotto 150 ms, memoria di processo sotto 512 MiB sul corpus da 1 milione. Sono obiettivi da validare. |
| Molti file grandi, sparse, compressi, due hard link, junction ciclica, Unicode e percorsi lunghi | Verificare totali attesi con fixture riproducibile e confronto a campione con gli strumenti del sistema. Nessun accesso al contenuto dei file o download cloud. |
| USB reale e cartelle negate | Navigazione utilizzabile durante l’I/O. Il comando Annulla risponde subito nella UI, il worker chiude appena termina l’I/O pendente. Lo scollegamento lascia consultabile lo storico. |
| Spazio quasi esaurito, crash del writer e scansioni sovrapposte | L’ultimo snapshot completo resta leggibile. Nessun evento di una vecchia scansione modifica quella nuova. Il messaggio di errore consente di ripartire su una cartella o un indice più piccolo. |
| Pulizia su fixture sacrificabile | File bloccati, cartella modificata dopo l’anteprima, selezione padre/figlio, Cestino disabilitato, disco cambiato e ripristino. Controllare l’effettiva presenza nel Cestino e il contenuto dopo il ripristino. |

Per il primo collaudo sul PC: scegliere una cartella di sviluppo nota, verificare la classifica e aprire la prima voce. Ripetere sui due dischi e annotare tempi e copertura. Da M3 creare una nuova build nel progetto campione, ripetere la scansione e verificare il delta. Da M4 usare una copia di quella build per la prova di spostamento e ripristino.

## 9. Repository e comandi

In una nuova directory di progetto, con Flutter stable e Visual Studio con il workload **Desktop development with C++**, la sequenza iniziale su Windows è:

```powershell
flutter doctor -v
flutter devices
flutter create --platforms=windows,macos,linux --project-name disk_scope .
flutter pub get
flutter run -d windows
```

Prima di consegnare una milestone:

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build windows --release
```

Configurare GitHub Actions con runner Windows e versioni dichiarate. Aggiungere runner macOS/Linux in M5. Preparare README con schermate su dati sintetici, istruzioni di build, limiti delle metriche, piattaforme testate e benchmark riproducibile. Versionare i generatori delle fixture, escludere database, log con percorsi personali e snapshot reali. La scelta della licenza e l’apertura pubblica del repository spettano al proprietario.

## 10. Prompt iniziale da incollare in Codex

> Leggi PIANO_IMPLEMENTAZIONE_DISCO.md e le istruzioni del repository. Implementa M0 e M1 e fermati alla prima build Windows verificabile. Se il repository è vuoto, inizializzalo come app Flutter desktop. Se esiste già, integrati nella sua struttura. Voglio poter scegliere il disco interno, un disco USB o una cartella, vedere file e cartelle ordinati per dimensione mentre la scansione prosegue, entrare nelle sottocartelle, aprire una posizione e annullare. Per M1 etichetta chiaramente le dimensioni logiche. Usa dati reali nel percorso normale e fixture solo nei test. Mantieni queste milestone in sola lettura rispetto ai file analizzati. Esegui i controlli disponibili e prepara una build Release con tutte le dipendenze accanto all’eseguibile. Se il tuo ambiente non è Windows, prepara la CI Windows e distingui build verificata, test eseguiti e prova fisica su USB ancora da svolgere. Alla fine riporta i comandi, il percorso della build o dell’artefatto CI, i risultati misurati e la procedura di prova sui due dischi.

Per le iterazioni successive: indicare a Codex la milestone desiderata, allegare il risultato del collaudo precedente e chiedere di soddisfare i criteri di uscita prima di passare alla successiva.

## Riferimenti tecnici

- [Flutter desktop](https://docs.flutter.dev/platform-integration/desktop) e [toolchain Windows](https://docs.flutter.dev/platform-integration/windows/setup)
- [Integrazione Flutter con Windows e FFI](https://docs.flutter.dev/platform-integration/windows/building)
- [Enumerazione Windows con identità e allocazione](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_extd_dir_info) e [metadati di dimensione e hard link](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_standard_info)
- [Flag del Cestino Windows](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nf-shobjidl_core-ifileoperation-setoperationflags) e [callback prima dell’operazione](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nf-shobjidl_core-ifileoperationprogresssink-predeleteitem)
- [Foundation FileManager su macOS](https://developer.apple.com/documentation/foundation/filemanager/trashitem%28at%3Aresultingitemurl%3A%29) e [GIO Trash su Linux](https://docs.gtk.org/gio/method.File.trash.html)
