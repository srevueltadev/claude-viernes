# Claude Viernes

Un compañero para **Claude Code** en Mac y Windows. Un muñequito animado te dice en todo momento qué está haciendo Claude, te avisa cuando te necesita y te deja responder, lanzar comandos y vigilar tu límite de uso sin cambiar de ventana. Y si quieres, le hablas: se llama Viernes.

| Mac (arriba de la pantalla) | Windows (encima de la barra de tareas) |
|:---:|:---:|
| <img width="430" alt="Claude Viernes abierto en la parte superior de la pantalla de un Mac" src="docs/images/island-open.png" /> | <img width="400" alt="Claude Viernes abierto encima de la barra de tareas de Windows" src="docs/images/windows-open.png" /> |

**Descargar:** [ClaudeViernes.exe para Windows](https://github.com/srevueltadev/claude-viernes/releases/download/windows-v0.3.0-beta/ClaudeViernes.exe) · en Mac, [se instala desde el código](#en-mac) en un minuto.

<br>

## Lo que hace por ti

**Te cuenta qué pasa.** Cerrada, la píldora muestra al muñeco, lo que hace Claude y cuánto lleva. Pasa el ratón y se abre: el archivo que está editando, el comando que ejecuta, su lista de tareas (`TASKS 2/5`) y, cada pocos segundos, lo último que Claude escribió.

**Te avisa cuando te necesita.** Se pone ámbar, se abre sola y te dice qué quiere hacer antes de que digas que sí: `Allow? $ rm -rf build`, `Allow? Edit main.swift`. **✓ Yes** y **✕ No** responden en esa sesión, como si pulsaras Enter o Esc tú mismo.

**Te resume lo hecho.** Al terminar: `Finished in 3m · 2 files +6 −5`. Un clic abre el `git diff` de ese turno en tu editor. Si hizo commit, push o pasaron los tests, lo celebra.

**Te deja actuar.** ⏹ Stop (con confirmación) interrumpe a Claude. Cuando el contexto pasa del 80 %, aparece un botón `/compact 86%`. Un clic en el archivo lo abre en tu editor.

**Y te cuida un poco.** Al 90 % del límite de 5 horas te avisa una vez por ventana. De 11 de la noche a 6 de la mañana, el muñeco duerme. Si un comando falla, se asusta; en trabajos largos, se toma un café.

<img width="1085" alt="Claude Viernes en la Touch Bar de un MacBook: el muñeco trabajando y los botones de las páginas a la derecha" src="docs/images/touchbar-status.png" />

<br>

## Las cuatro páginas

Los botones de la derecha cambian de página.

| Página | Qué tiene |
|---|---|
| **Estado** (el muñeco) | Qué hace Claude ahora, tareas, ⏹ Stop, ✓ / ✕ cuando pide permiso, /compact. Un clic en el muñeco te lleva a la sesión. |
| **/** (comandos) | Todos los slash commands: los de Claude Code, los tuyos, los del proyecto y los de tus plugins. Primero los que usaste hace poco, tus respuestas rápidas (en verde), copiar la última respuesta o el último bloque de código, el modo de permisos (`⇧⇥ Plan`) y Opus / Sonnet / Haiku. |
| **Sesiones** (los tres puntos) | Cada sesión de Claude Code abierta, con su proyecto y rama, un punto de color (ámbar te necesita, terracota trabaja, verde terminó) y cuánto lleva. Clic para ir a ella, y ✓ / ✕ si pide permiso. |
| **Estadísticas** (las barras) | Uso del plan de 5 horas y semanal, contexto usado y los tokens, prompts y sesiones de hoy. |

Al hacer clic en un comando se escribe en la ventana donde corre Claude; tú pulsas Enter, o activas *Run slash commands right away* para que se envíe solo. Las respuestas rápidas se editan en `~/.claude/claudebar/replies.txt`, una por línea.

| Comandos | Estadísticas |
|:---:|:---:|
| <img width="420" alt="Página de comandos en Windows" src="docs/images/windows-commands.png" /> | <img width="420" alt="Página de estadísticas en Windows" src="docs/images/windows-stats.png" /> |

<br>

## Avisos, atajos y foco

- **Notificaciones** cuando una sesión te necesita o termina, solo si no estás mirando su ventana. En Mac traen botones Allow / Deny; en Windows, un clic te lleva a la sesión.
- **Sonidos** al pedirte algo (activado) y al terminar (desactivado). Los cambias en el menú.
- **Voz:** *Voice → Speak* en el menú. Dice quién te necesita y para qué, cuándo terminó y cuántos archivos cambió, en español o en inglés, con la voz más natural que tengas instalada.
- **Atajos desde cualquier app:**

  | | Mac | Windows |
  |---|---|---|
  | Sí | ⌃⌥⌘Y | Ctrl+Alt+Shift+Y |
  | No | ⌃⌥⌘N | Ctrl+Alt+Shift+N |
  | Parar a Claude | ⌃⌥⌘. | Ctrl+Alt+Shift+. |
  | Ir a la sesión | ⌃⌥⌘J | Ctrl+Alt+Shift+J |
  | Foco | tecla de la Touch Bar | Ctrl+Alt+Shift+F |

- **Foco:** 25 minutos sin voz, sonidos, notificaciones ni ventanas que se abren solas. Al acabar te cuenta qué pasó mientras tanto: cuántas tareas terminó Claude y dónde, y qué sesiones te esperan. También respeta los momentos de silencio del sistema (un Foco del Mac; en Windows, presentaciones y pantalla completa).

<br>

## Viernes, el asistente de voz

Actívalo en el menú (*Assistant: answers to “Viernes”*). Mientras está activo, el micrófono queda abierto y el sistema lo indica. Di su nombre y habla con normalidad:

- **"Viernes, ¿cómo vas?"** te cuenta la tarea, el progreso y qué está haciendo Claude. También entiende *¿cuánto contexto llevo?*, *¿cómo va el límite?*, *¿qué dijo?*, *¿cuántas sesiones?* y *detente*.
- **"Viernes, haz commit"** o cualquier otra cosa que no sea una pregunta se le envía a Claude tal cual. Cuando Claude responde, Viernes te lo lee y se queda escuchando unos segundos más, para seguir la conversación sin repetir su nombre.
- Si Claude pide permiso en un turno que empezaste hablando, Viernes te lo pregunta y respondes "sí" o "no".

La voz se reconoce en tu propio ordenador; no sale audio a internet. En Windows es una beta y necesita el reconocimiento de voz de tu idioma (Configuración → Hora e idioma → Voz). ¿Prefieres otro nombre? Mira [Ajustes avanzados](#ajustes-avanzados).

<br>

## Instalar

### En Windows

Windows 10 u 11 de 64 bits, con [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) instalado.

1. Descarga **[ClaudeViernes.exe](https://github.com/srevueltadev/claude-viernes/releases/download/windows-v0.3.0-beta/ClaudeViernes.exe)** (unos 70 MB; no necesitas instalar .NET).
2. Ábrelo. Como la beta aún no está firmada, Windows puede mostrar **"Windows protegió tu PC"**: **Más información → Ejecutar de todas formas**.
3. Acepta. Se copia en `%LOCALAPPDATA%\ClaudeViernes`, añade sus hooks a `%USERPROFILE%\.claude\settings.json` (guardando antes una copia) y arranca al iniciar sesión. Si tenías una versión anterior con otro nombre, la reemplaza y conserva tus ajustes.
4. Abre una sesión nueva de Claude Code y mira encima de la barra de tareas.

Puedes arrastrar la píldora a donde quieras; la recuerda. Con el botón derecho en su icono de la bandeja tienes todas las opciones.

### En Mac

macOS 12 o superior y las herramientas de línea de comandos de Xcode (`xcode-select --install`).

```bash
git clone https://github.com/srevueltadev/claude-viernes.git
cd claude-viernes
./install.sh --login
```

Compila la app, la copia a `/Applications`, añade los hooks a `~/.claude/settings.json` (con copia de seguridad) y la deja arrancando al iniciar sesión. Sin `--login`, la abres tú.

- **Permiso de accesibilidad:** la primera vez que pulses un comando o ✓ / ✕, macOS te pedirá dejar que Claude Viernes controle el ordenador (Ajustes del Sistema → Privacidad y seguridad → Accesibilidad). Si tienes un certificado de Apple Development, la app se firma con él y el permiso se mantiene entre compilaciones; si no, ejecuta una vez `./make-signing-cert.sh` antes de instalar.
- **¿Ya tienes una status line propia?** El instalador no la toca, pero así no verás el uso del plan. Añade esto al principio de tu script:

  ```bash
  input=$(cat)
  [ -x "$HOME/.claude/claudebar/claudebar-statusline.sh" ] && printf '%s' "$input" | "$HOME/.claude/claudebar/claudebar-statusline.sh"
  ```

**¿Dónde aparece?** En los MacBook con Touch Bar, en la Touch Bar (o arriba de la pantalla, si lo prefieres). En los MacBook con notch, alrededor del notch. En cualquier otro Mac, como una píldora negra arriba en el centro.

<br>

## Ajustes

Casi todo está en el menú: el icono de la barra de menús en Mac, o el icono de la bandeja (botón derecho) en Windows.

| Ajuste | Qué hace |
|---|---|
| Only while Claude is running | Aparece solo mientras Claude está abierto y desaparece unos segundos después de cerrarlo. |
| Pop up when status changes | Se abre sola cuando Claude te necesita o termina. |
| Run slash commands right away | Envía el comando además de escribirlo. |
| Sound when Claude needs you / finishes | Los dos sonidos. |
| Notify… | Notificaciones de las sesiones que no estás mirando. |
| Shortcuts | Los atajos globales. |
| Focus for 25 min | Empieza o termina un foco. |
| Voice | Hablar o no, idioma y voz. |
| Assistant | Viernes escucha su nombre. |
| Edit Quick Replies… | Abre el archivo de respuestas rápidas. |
| Sleep at night (Windows) | El muñeco duerme de 11 p. m. a 6 a. m. |
| Position (Windows) | Encima de la barra de tareas, arriba de la pantalla o donde la arrastraste. |
| Preview animation | Ver cada animación. |
| Check for updates automatically | Busca actualizaciones una vez al día. |

### Ajustes avanzados

| | Mac (`defaults write com.touchbarclaude.app …`) | Windows (valor de texto en `HKEY_CURRENT_USER\Software\ClaudeViernes`) |
|---|---|---|
| Otro nombre para el asistente | `assistant.name "Jarvis"` | `AssistantName` = `Jarvis` |
| Duración del foco | `focus.minutes 50` | `FocusMinutes` = `50` |
| Editor para abrir archivos | `editor <bundle id>` | `Editor` = `code` (o la ruta completa) |
| Sin modo noche | `nightMode -bool NO` | menú *Sleep at night* |

Si no eliges editor, usa el que tiene abierta la sesión (VS Code, Cursor…), si no otro que esté abierto, y si no, la app predeterminada del archivo.

<br>

## Actualizar

Comprueba GitHub una vez al día y **siempre pregunta antes**.

- **Windows:** te llega una notificación y aparece *Update to …* en el menú. Descarga el nuevo `ClaudeViernes.exe`, comprueba su SHA-256 y se reinicia.
- **Mac:** aparece un punto en el icono y *Update Claude Viernes…* en el menú. Hace `git pull`, recompila y se reinicia. A mano: `cd claude-viernes && git pull && ./install.sh --login`.

## Desinstalar

- **Windows:** icono de la bandeja → *Uninstall Claude Viernes…* Quita sus hooks (el resto de tus ajustes de Claude Code se queda), el inicio automático y la app.
- **Mac:** `./install.sh --uninstall` quita la app, los hooks, la status line, el inicio automático y sus archivos en `~/.claude/claudebar`.

<br>

## Cómo funciona por dentro

- Los **hooks** de Claude Code le avisan de lo que hace cada sesión: `hooks/claudebar-hook.sh` en Mac y `ClaudeViernes.exe --hook` en Windows. Los dos escriben los mismos archivos en `~/.claude/claudebar`.
- Una **status line** silenciosa guarda el uso del plan y el tamaño del contexto que Claude Code le pasa.
- La app lee esos archivos, las transcripciones de `~/.claude/projects` y los archivos de la app de escritorio de Claude. Solo sale a internet para buscar actualizaciones, y eso se puede apagar.

| Carpeta | Contenido |
|---|---|
| `Sources/` | La app de Mac (Swift). |
| `hooks/`, `install.sh`, `build.sh` | Hooks e instalador del Mac. |
| `windows/ClaudeViernes/` | La app de Windows (C# y WPF). |
| `windows/tools/` | Exporta las animaciones del Mac a sprites para Windows, para que el muñeco sea idéntico. |
| `windows/tests/`, `.github/workflows/` | Compila y prueba la versión de Windows en una máquina Windows real en cada cambio. |

Compilar Windows tú mismo (en Windows, Mac o Linux con el SDK de .NET 9):

```bash
dotnet publish windows/ClaudeViernes/ClaudeViernes.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true
```

<br>

## Preguntas

**¿Es gratis?** Sí, con licencia MIT. Funciona en tu ordenador.

**¿Necesito una Touch Bar?** No. Sin Touch Bar vive en la parte superior de la pantalla del Mac, o encima de la barra de tareas en Windows.

**¿Funciona con la app de escritorio de Claude y con VS Code?** Sí: con Claude Code en la terminal, en VS Code y otros editores, y en la app de Claude.

**¿Lo hace Anthropic?** No. Es un proyecto independiente, sin relación con Anthropic.

<br>

## Créditos y licencia

Original [Touchbar Claude](https://github.com/nokzon/touchbar-claude) made by [Janelle Tan](https://github.com/nokzon): el muñeco, sus animaciones y el seguimiento de sesiones son suyos.

Claude Viernes por [Santiago Revuelta](https://github.com/srevueltadev). Publicado bajo la [licencia MIT](LICENSE).
