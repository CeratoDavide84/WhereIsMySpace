# Where Is My Space?

**Trova cosa occupa spazio e scopri cosa è cresciuto tra due scansioni.**

Where Is My Space? è un analizzatore di spazio disco che funziona offline. Su Windows puoi analizzare un’intera unità. Su Windows, macOS e Linux puoi iniziare da una cartella e risalire dai progetti più grandi fino al singolo file.

[Scarica Windows x64](https://github.com/CeratoDavide84/WhereIsMySpace/releases/latest) · [Anteprima macOS e Linux](https://github.com/CeratoDavide84/WhereIsMySpace/releases/tag/v0.7.0) · [Guida tecnica](docs/guida-tecnica.md)

![La vista Esplora mostra lo stesso progetto selezionato nell’elenco e nella treemap](docs/treemap-m2.jpg)

## Cosa puoi fare

| Vista | A cosa serve |
| --- | --- |
| **Unità** | Controlla lo spazio libero e avvia l’analisi di un disco o di una cartella. Puoi configurare esclusioni e scegliere dove tenere l’indice. |
| **Esplora** | Usa l’elenco e la treemap sincronizzati per capire quali voci occupano più spazio. Ordina per nome, dimensione, quota della cartella o ultima modifica. Puoi aprire la posizione in Esplora file e copiare i percorsi selezionati. |
| **Crescita** | Confronta le ultime due scansioni dello stesso perimetro per individuare file o cartelle nuovi, rimossi o ridimensionati. |
| **Da esaminare** | Individua possibili candidati da controllare, tra cui output di build .NET, Flutter e CMake, cache, pesi AI e checkpoint. |

Su Windows puoi selezionare più elementi e spostarli nel **Cestino** con una sola conferma. La barra di avanzamento indica l’elemento in corso e gli esiti. I suggerimenti sono solo da esaminare e ogni spostamento richiede una tua scelta.

## Download e primo avvio

| Sistema | Disponibilità |
| --- | --- |
| **Windows 11 x64** | Estrai lo ZIP e avvia `where_is_my_space.exe`. Mantieni le DLL e la cartella `data` accanto all’eseguibile. |
| **macOS · Apple Silicon e Intel** | Estrai lo ZIP dell’anteprima e apri l’app. Il pacchetto non è notarizzato. |
| **Linux x64** | Estrai l’archivio dell’anteprima e avvia `bundle/where_is_my_space`. Serve un ambiente desktop con GTK 3. Il pacchetto è stato collaudato su Ubuntu 24.04. |

Scegli **Scegli cartella** e poi apri **Esplora** per navigare nei risultati. Dopo la seconda scansione della stessa cartella, usa **Crescita** per capire dove è cambiato lo spazio occupato.

Su macOS e Linux l’anteprima mostra le dimensioni logiche, salta i link simbolici e salva le scansioni in locale. L’elenco delle unità, l’allocazione su disco, l’aggiornamento NTFS e il Cestino sono disponibili nella versione Windows.

## Come leggere i risultati

**Logica** è la lunghezza dei file. **Su disco** è lo spazio allocato che l’app riesce a misurare. Quando l’allocazione è disponibile, gli hard link vengono conteggiati una sola volta per lo spazio su disco. **Copertura** segnala percorsi esclusi, accessi negati e altri casi che limitano la misura.

**Riapertura e aggiornamento.** L’app riapre l’ultimo risultato salvato. Su NTFS usa il journal USN quando disponibile per rileggere le voci interessate dalle modifiche. Se il journal contiene lacune, l’app le segnala e indica quando serve rianalizzare il perimetro.

**Dati locali.** Le scansioni leggono i metadati del filesystem e funzionano senza servizi online. L’indice rimane sul computer nella directory dati dell’app. Su Windows la posizione predefinita è `%LOCALAPPDATA%\WhereIsMySpace\index`.

**Cestino.** Lo spostamento è disponibile sui dischi fissi NTFS compatibili con il Cestino di Windows. I file spostati continuano a occupare spazio finché restano nel Cestino.

## Sviluppo e segnalazioni

La [guida tecnica](docs/guida-tecnica.md) documenta la compilazione, il comportamento dell’indice, i collaudi NTFS e i benchmark riproducibili. Il [piano di implementazione](PIANO_IMPLEMENTAZIONE_DISCO.md) descrive l’architettura e le tappe del progetto.

Per segnalare un problema, usa [GitHub Issues](https://github.com/CeratoDavide84/WhereIsMySpace/issues) e indica la versione dell’app, il sistema e il filesystem. Se alleghi una schermata o un log, rimuovi i nomi e i percorsi privati.
