"""Skate 3 for Garry's Mod setup: pick your Garry's Mod folder and your own
Skate 3 (Xbox 360) disc image or extracted game, and this installs the S3GM
addon into garrysmod/addons/skate3 (replacing any older copy), the skate
module into garrysmod/lua/bin, converts the game data the mod needs into
garrysmod/data/skate3 and the skate sounds into garrysmod/sound/skate3. Run it
once, and again after an update.

Nothing from the game is downloaded or bundled: everything comes off the disc
you pick, on your own machine.

    skate3_setup.py                      the setup window
    skate3_setup.py --window [--game <iso|xex>] [--gmod <folder>]
                                         the window, filled in with these
    skate3_setup.py --game <iso|xex>     the same without a window
          [--gmod <garrysmod folder>]
          [--no-addon]                   leave addons/skate3 alone (the
                                         Workshop copy is used)
"""
from pathlib import Path
import argparse, os, queue, re, runpy, shutil, sys, tempfile, threading, traceback

FROZEN = getattr(sys, 'frozen', False)
# The packaged app carries the engine's converters and the modules here.
ROOT = Path(getattr(sys, '_MEIPASS', Path(__file__).resolve().parent))
HERE = Path(__file__).resolve().parent
# The folder the player opened: in the download this file sits in
# S3GM-setup/setup-files, and only the launchers and README are above it.
TOP = HERE.parent if HERE.name == 'setup-files' else HERE
# No __pycache__ folders left behind in the download.
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(HERE))

import audio, audio_cache, convert, gestures, names, park, skeleton, ui, xdvdfs  # noqa: E402
from syncdir import same_bytes, sync_tree, write_if_changed  # noqa: E402

MODULES = ('gmcl_skate3_win64.dll', 'gmcl_skate3_linux64.dll', 'gmcl_skate3_osx64.dll')
# What the converters read off the disc, so an ISO needs only these copied out.
FROM_DISC = {
    'default.xex',
    'data/big/miscload.big',
    'data/big/miscboot.big',
    'data/big/db.big',
    'data/content/createacharacter.big',
    *audio.FROM_DISC,
    *names.FROM_DISC,
    *ui.FROM_DISC,
    *skeleton.FROM_DISC,
    *park.FROM_DISC,
}
FROM_DISC_FOLDERS = ('data/anim/',)
# The engine's top-level scripts the converters run as steps, and the ones
# those import as siblings.
TASK_SCRIPTS = ('prepare_runtime_huds', 'prepare_hud', 'extract_session_marker',
                'install_prepared_hud', 'extract_default_skater')


def converter_modules(engine):
    """Module names of every engine file the conversion can load. The
    packager bundles these and the self-test imports them."""
    tools = engine / 'tools'
    names = []
    for path in sorted(tools.rglob('*.py')):
        rel = path.relative_to(tools)
        parts = rel.with_suffix('').parts
        if parts[-1].startswith('test_') or parts[-1] == '__init__':
            continue
        if len(parts) == 1 and parts[0] not in TASK_SCRIPTS:
            continue
        if parts[0] == 'mixamo_to_skate' or parts[:2] == ('vendor', 'university'):
            continue
        if parts[:2] == ('asset_pipeline', 'build_map') or parts[:2] == ('asset_pipeline', 'finish_character'):
            continue
        names.append('tools.' + '.'.join(parts))
    return names


def windows_drives():
    """Every local hard drive and removable drive letter (C:\\, D:\\, ...)."""
    import ctypes
    kernel = ctypes.windll.kernel32
    kernel.SetErrorMode(1)  # an empty card reader must not pop up "no disk"
    mask = kernel.GetLogicalDrives()
    drives = []
    for i in range(26):
        if mask & (1 << i):
            drive = f'{chr(65 + i)}:\\'
            if kernel.GetDriveTypeW(drive) in (2, 3):
                drives.append(Path(drive))
    return drives


def steam_roots():
    roots = []
    if os.name == 'nt':
        try:
            import winreg
            for hive, key_name, value in ((winreg.HKEY_CURRENT_USER, r'Software\Valve\Steam', 'SteamPath'),
                                          (winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath'),
                                          (winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\Valve\Steam', 'InstallPath')):
                try:
                    with winreg.OpenKey(hive, key_name) as key:
                        roots.append(Path(winreg.QueryValueEx(key, value)[0]))
                except OSError:
                    pass
        except ImportError:
            pass
        roots += [Path(os.environ.get('ProgramFiles(x86)', r'C:\Program Files (x86)')) / 'Steam']
        # Steam itself or a game library can sit on any drive, under any of the usual names.
        try:
            drives = windows_drives()
        except Exception:
            drives = []
        for drive in drives:
            roots += [drive / name for name in ('Steam', 'SteamLibrary', 'Steam Library', 'Program Files (x86)/Steam',
                                                 'Program Files/Steam', 'Games/Steam', 'Games/SteamLibrary',
                                                 'Games/Steam Library')]
    else:
        home = Path.home()
        roots += [home / 'Library/Application Support/Steam', home / '.local/share/Steam', home / '.steam/steam', home / '.steam/root',
                  home / '.var/app/com.valvesoftware.Steam/.local/share/Steam']
    return [r for r in roots if r.is_dir()]


def libraries(root):
    found = [root]
    for vdf in (root / 'steamapps/libraryfolders.vdf', root / 'config/libraryfolders.vdf'):
        if vdf.is_file():
            text = vdf.read_text(encoding='utf-8', errors='replace')
            # New format: "path" "D:\\SteamLibrary"; old format: "1" "D:\\SteamLibrary".
            paths = re.findall(r'"path"\s+"([^"]+)"', text) + re.findall(r'"\d+"\s+"([^"]*[\\/][^"]*)"', text)
            found += [Path(p.replace('\\\\', '\\')) for p in paths]
    return found


def gmod_install_names(library):
    """GarrysMod, or whatever folder name the library's Gmod manifest says."""
    names = ['GarrysMod']
    manifest = library / 'steamapps/appmanifest_4000.acf'
    if manifest.is_file():
        match = re.search(r'"installdir"\s+"([^"]+)"', manifest.read_text(encoding='utf-8', errors='replace'))
        if match and match.group(1) not in names:
            names.insert(0, match.group(1))
    return names


def is_garrysmod(folder):
    # Every real install has gameinfo.txt; a folder left behind by an uninstall
    # (addons, cfg, data...) doesn't.
    return (folder / 'gameinfo.txt').is_file()


def garrysmod_in(picked):
    """The garrysmod folder for whatever the player picked: the garrysmod folder
    itself, the GarrysMod folder, a Steam library or its steamapps/common, or a
    whole drive. None if there's no Gmod in there."""
    picked = Path(picked)
    for candidate in (picked, picked / 'garrysmod', picked / 'GarrysMod/garrysmod', picked / 'common/GarrysMod/garrysmod',
                      picked / 'steamapps/common/GarrysMod/garrysmod'):
        if candidate.is_dir() and is_garrysmod(candidate):
            return candidate
    roots = [picked] + [picked / name for name in ('Steam', 'SteamLibrary', 'Steam Library', 'Program Files (x86)/Steam',
                                                   'Program Files/Steam', 'Games/Steam', 'Games/SteamLibrary')]
    libraries_found = [library for root in roots if (root / 'steamapps').is_dir() for library in libraries(root)]
    for library in libraries_found:
        for name in gmod_install_names(library):
            folder = library / 'steamapps/common' / name / 'garrysmod'
            if is_garrysmod(folder):
                return folder
    return None


def gmod_holding_setup():
    """The garrysmod folder this setup was unpacked into, if it was."""
    for folder in HERE.parents:
        if folder.name.lower() == 'garrysmod' and is_garrysmod(folder):
            return folder
    return None


def find_gmod():
    """The garrysmod folder to install into, or None: the one this setup sits
    in, else the first real Garry's Mod install found. A leftover garrysmod
    folder from an old install (no gameinfo.txt) is skipped."""
    holding = gmod_holding_setup()
    if holding is not None:
        return holding
    seen = set()
    for root in steam_roots():
        for library in libraries(root):
            key = str(library).lower().rstrip('\\/')
            if key in seen:
                continue
            seen.add(key)
            for name in gmod_install_names(library):
                folder = library / 'steamapps/common' / name / 'garrysmod'
                if is_garrysmod(folder):
                    return folder
    return None


def own_module():
    """This computer's skate module (the Mac download carries only its own)."""
    if os.name == 'nt':
        return 'gmcl_skate3_win64.dll'
    return 'gmcl_skate3_osx64.dll' if sys.platform == 'darwin' else 'gmcl_skate3_linux64.dll'


def module_dir():
    """Where the skate modules come from: inside the app, or beside setup in
    the CI download (skate3-gmod/garrysmod/lua/bin)."""
    for folder in (ROOT / 'bin', HERE.parent / 'garrysmod/lua/bin'):
        if (folder / own_module()).is_file():
            return folder
    return None


def addon_dir():
    """The Lua addon: inside the app, in a source checkout, or in the CI
    download (skate3-gmod/garrysmod/addons/skate3/lua)."""
    for folder in (ROOT / 'addon/lua', HERE.parent / 'addon/lua', HERE.parent / 'garrysmod/addons/skate3/lua'):
        if (folder / 'autorun').is_dir():
            return folder
    return None


def engine_dir():
    """The engine's converters: bundled in the app, or SKATE3_ENGINE when
    running from source (the Linux script fetches them there)."""
    if (ROOT / 'tools/asset_pipeline').is_dir():
        return ROOT
    env = os.environ.get('SKATE3_ENGINE')
    if env and (Path(env) / 'tools/asset_pipeline').is_dir():
        return Path(env)
    if env:
        # Started by the launcher, so it fetched them, yet they aren't there:
        # say where it looked, so a broken download can be deleted.
        raise RuntimeError(f'The Skate 3 engine converters are missing from {env} (no tools/asset_pipeline in it). '
                           f'Delete the folder {Path(env).parent} and run {launcher()} again; '
                           'if it keeps happening, an antivirus may be removing files there.')
    raise RuntimeError('The Skate 3 engine converters are missing: start the setup with '
                       + launcher() + ', not skate3_setup.py itself. It fetches the converters and its own Python.')


def launcher():
    """The script that fetches the converters and starts this, for this OS."""
    if os.name == 'nt':
        return 'S3GM-setup-Windows.bat'
    return 'S3GM-setup-Mac.command' if sys.platform == 'darwin' else 'S3GM-setup-Linux.sh'


def relaunch():
    """Started straight from skate3_setup.py (a double-click opens .py files
    with whatever Python is installed): hand over to the launcher, which
    fetches the converters and a Python they work with. Returns its exit code,
    or None when this run is already the launcher's."""
    if FROZEN or os.environ.get('SKATE3_ENGINE') or (ROOT / 'tools/asset_pipeline').is_dir():
        return None
    import subprocess
    if os.name == 'nt':
        script = HERE / 'windows-setup.ps1'
        command = ['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script)]
    else:
        script = HERE / 'skate3-setup.sh'
        command = ['bash', str(script)]
    if not script.is_file():
        return None
    print(f'Starting {script.name}, which fetches what the setup needs...', flush=True)
    return subprocess.call(command + sys.argv[1:])


def game_folder(selected, work, report):
    """An extracted game folder for what the player picked: the folder
    holding default.xex, or the needed files copied out of an ISO."""
    selected = Path(selected)
    if selected.is_dir():
        selected = selected / 'default.xex'
    if selected.suffix.lower() == '.iso':
        report('Reading your Skate 3 disc image')
        out = work / 'disc'
        with xdvdfs.Image(selected) as disc:
            disc.extract(out, lambda p: p in FROM_DISC or p.startswith(FROM_DISC_FOLDERS), report)
        return out / 'default.xex'
    return selected


def s3gm_version():
    """The S3GM version this setup installs, like 'v2.2.1 (early test 6)'."""
    try:
        text = (HERE / 'VERSION').read_text(encoding='utf-8').strip()
        if text:
            return text
    except OSError:
        pass
    addon = addon_dir()
    if addon is not None:
        try:
            match = re.search(r'lua build: (v[^"\s]+)', (addon / 'skate3/cl_skate3.lua').read_text(encoding='utf-8'))
            if match:
                return match.group(1)
        except OSError:
            pass
    return ''


WORKSHOP_ID = '3814357793'
WORKSHOP_NOTE = ('You\'re also subscribed to S3GM on the Steam Workshop. That\'s fine while it\'s the same version; '
                 'if the game seems older than this, unsubscribe from it: '
                 'steamcommunity.com/sharedfiles/filedetails/?id=' + WORKSHOP_ID)


def workshop_copy(gmod):
    """True when the Steam Workshop S3GM is downloaded next to this Garry's Mod."""
    steamapps = Path(gmod).parent.parent.parent
    return (steamapps / 'workshop/content/4000' / WORKSHOP_ID).is_dir()


# Everything setup puts inside the garrysmod folder, for Uninstall. Keep it in
# step with install() and with $Installed in windows-setup.ps1 (a test checks
# the two match). s3gm_futura.ttf is the font's name before v2.2.2.
INSTALLED = ('addons/skate3', 'data/skate3', 'sound/skate3', 'materials/skate3/park',
             'resource/fonts/s3gm_futura_b.ttf', 'resource/fonts/s3gm_futura.ttf',
             *('lua/bin/' + m for m in MODULES))
WORKSHOP_URL = 'steamcommunity.com/sharedfiles/filedetails/?id=' + WORKSHOP_ID
# Set when the player ticked "also delete setup's downloads": they go once the window closes.
CACHE_LATER = threading.Event()


def helper_cache():
    """Setup's own downloads (Python, the engine's converters, vgmstream),
    where the launchers keep them: %LOCALAPPDATA%\\skate3-gmod or
    ~/.cache/skate3-gmod."""
    if os.name == 'nt':
        base = os.environ.get('LOCALAPPDATA') or str(Path.home() / 'AppData/Local')
    else:
        base = os.environ.get('XDG_CACHE_HOME') or str(Path.home() / '.cache')
    return Path(base) / 'skate3-gmod'


def installed_files(gmod):
    """What of S3GM's is in this garrysmod folder now, as paths inside it."""
    gmod = Path(gmod)
    return [gmod / p for p in INSTALLED if (gmod / p).exists() or (gmod / p).is_symlink()]


def remove_path(path):
    """Deletes one file or folder (a link is removed, never followed)."""
    path = Path(path)
    if path.is_symlink() or not path.is_dir():
        path.unlink()
        return

    def writable(func, name, _):
        # A read-only file or folder (it happens on Windows and on a Mac) is made writable and tried again.
        os.chmod(os.path.dirname(name), 0o700)
        if not os.path.islink(name):
            os.chmod(name, 0o700 if os.path.isdir(name) else 0o600)
        func(name)
    if sys.version_info >= (3, 12):
        shutil.rmtree(path, onexc=writable)
    else:
        shutil.rmtree(path, onerror=writable)


def uninstall(gmod, report):
    """Removes everything setup put in this garrysmod folder (INSTALLED) and
    nothing else. Returns what couldn't be removed, for the caller to show."""
    found = garrysmod_in(gmod)
    if found is None:
        raise RuntimeError(f"There's no Garry's Mod in {gmod}. Pick the garrysmod folder inside GarrysMod.")
    gmod = found
    problems = []
    items = installed_files(gmod)
    if not items:
        report(f'Nothing of S3GM\'s is in {gmod}.')
    for path in items:
        try:
            remove_path(path)
            report(f'Removed {path}')
        except OSError as error:
            problems.append(f'{path}: {error}')
            report(f'Couldn\'t remove {path} ({error})')
    # materials/skate3 holds only the park pieces; leave the folder if anything else is in it.
    try:
        (gmod / 'materials/skate3').rmdir()
    except OSError:
        pass
    if problems:
        problems.insert(0, 'Close Garry\'s Mod, then press Uninstall again.')
    return problems


def remove_cache(report):
    """Deletes setup's own downloads. Run last, once the window is closed:
    the Python running this setup lives there."""
    cache = helper_cache()
    if cache.name != 'skate3-gmod' or not cache.is_dir():
        return True
    try:
        remove_path(cache)
        report(f'Removed setup\'s downloads in {cache}')
        return True
    except OSError as error:
        report(f'Couldn\'t remove all of {cache} ({error}); delete that folder yourself.')
        return False


def uninstall_note(gmod, problems=(), cache=False):
    """What the window says once Uninstall is done."""
    text = f'S3GM is uninstalled from {gmod}.' if not problems else \
        'S3GM is partly uninstalled. These couldn\'t be removed:\n\n' + '\n'.join(problems)
    if cache:
        text += '\n\nSetup\'s own downloads are deleted when you close setup.'
    if workshop_copy(gmod):
        text += ('\n\nYou\'re still subscribed to S3GM on the Steam Workshop. Unsubscribe there too, or Garry\'s Mod '
                 'keeps loading it: ' + WORKSHOP_URL)
    else:
        text += '\n\nIf you ever subscribed to S3GM on the Steam Workshop, unsubscribe there too: ' + WORKSHOP_URL
    return text


def put_module(src, dst):
    """Copies a skate module over an older one. An old copy that is read-only
    or belongs to someone else (it happens on a Mac) is made writable or
    replaced, and an unchanged one is left alone; a module the game has open
    (Windows) gets a plain message."""
    src, dst = Path(src), Path(dst)
    try:
        if dst.is_file() and same_bytes(src, dst):
            return
    except OSError:
        pass
    try:
        shutil.copyfile(src, dst)
    except PermissionError as first:
        try:
            if os.name != 'nt':
                dst.chmod(0o644)
            shutil.copyfile(src, dst)
        except OSError:
            try:
                dst.unlink()
                shutil.copyfile(src, dst)
            except OSError as error:
                raise RuntimeError(
                    f"Couldn't replace {dst.name} in {dst.parent} ({first}). Close Garry's Mod, then run "
                    f"setup again. If it still fails, the old file is locked: delete {dst} yourself "
                    f"(on a Mac, in Terminal: chmod u+w '{dst}') and run setup again.") from error
    if os.name != 'nt':
        dst.chmod(0o755)


def install_addon(gmod, wanted, report):
    """The addon this setup carries goes in addons/skate3, replacing an older
    copy, and loads instead of the Workshop one. With wanted False an old copy
    is removed so the Workshop one is used."""
    local = gmod / 'addons/skate3'
    if not wanted:
        if (local / 'lua/skate3').is_dir():
            shutil.rmtree(local, ignore_errors=True)
            report(f'Removed the old addon copy in {local}; the Workshop one is used now')
        report('Subscribe to "S3GM: Skate 3 in Gmod" on the Steam Workshop if you haven\'t yet: '
               'steamcommunity.com/sharedfiles/filedetails/?id=3814357793')
        return
    addon = addon_dir()
    if addon is None:
        raise RuntimeError('The Lua addon is missing from this setup.')
    # Each folder is made to match this setup's copy, so files an update
    # removed don't linger, but a file that hasn't changed isn't rewritten.
    sync_tree(addon, local / 'lua')
    if (addon.parent / 'addon.json').is_file():
        write_if_changed(local / 'addon.json', (addon.parent / 'addon.json').read_bytes())
    # The spawn menu and weapon switcher icons sit beside the Lua, the
    # fallback font for the minimal look, and the skatepark maps
    # (gm_skate3_*.bsp) Gmod lists once the addon is mounted.
    for name in ('materials', 'resource', 'maps'):
        if (addon.parent / name).is_dir():
            sync_tree(addon.parent / name, local / name)
    report(f'Installed the S3GM {s3gm_version()} addon in {local}'.replace('  ', ' '))


def install(selected, gmod, report, with_addon=True, audio_engine=False):
    """Installs everything; returns the problems in the optional steps (their
    text is also reported as they happen), for the caller to show plainly."""
    warnings = []
    found = garrysmod_in(gmod)
    if found is None:
        raise RuntimeError(f"There's no Garry's Mod in {gmod}. Pick the garrysmod folder inside GarrysMod.")
    gmod = found
    modules = module_dir()
    if modules is None:
        if sys.platform == 'darwin':
            raise RuntimeError('This is the Windows and Linux download. Get the Mac one (the zip ending in -Mac.zip) from the same place you got this one.')
        raise RuntimeError('The skate modules are missing from this setup.')
    bin_dir = gmod / 'lua/bin'
    bin_dir.mkdir(parents=True, exist_ok=True)
    for m in MODULES:
        if (modules / m).is_file():
            put_module(modules / m, bin_dir / m)
    report(f'Installed the skate module in {bin_dir}')
    install_addon(gmod, with_addon, report)

    data = gmod / 'data/skate3'
    data.parent.mkdir(parents=True, exist_ok=True)
    # Beside the output, so a disc image's files land on the same drive.
    with tempfile.TemporaryDirectory(prefix='skate3-setup-', dir=data.parent) as work:
        xex = game_folder(selected, Path(work), report)
        convert.convert(engine_dir(), xex, data, report)
        # Without these the score widget spells the trick IDs out itself.
        try:
            names.install(engine_dir(), xex.parent, data, report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t read the trick names ({error}); the score widget will spell them out.')
        # Skate 3's own on-screen look; without it the mod shows the minimal one.
        ui_folder = data / 'assets/ui'
        try:
            (ui_folder / 'setup-error.txt').unlink()
        except OSError:
            pass
        try:
            ui.export(engine_dir(), xex.parent, ui_folder,
                      data / 'assets/private/stock/skater-collections.json', report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t make the Skate 3 on-screen look ({error}); the mod will show the minimal look.')
            # The game's console says why, when it falls back.
            try:
                ui_folder.mkdir(parents=True, exist_ok=True)
                (ui_folder / 'setup-error.txt').write_text(f'{type(error).__name__}: {error}'[:300], encoding='utf-8')
            except OSError:
                pass
        # Hall of Meat's skeleton, Skate 3's own model; without it the mod draws plain X-ray bones.
        try:
            skeleton.export(engine_dir(), xex.parent, data / 'assets/skeleton', report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t read Hall of Meat\'s skeleton ({error}); Hall of Meat will show the X-ray bone lines.')
        # The D-pad gestures' hand shapes (peace signs, horns), from the converted gesture previews.
        try:
            gestures.export(engine_dir(), data / 'assets/private/stock/data/anim', data / 'assets/gestures', report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t read the gestures\' hand shapes ({error}); gestures will play with relaxed hands.')
        # The disc's own Futura as a real font, so the text is sharp at any resolution.
        try:
            ui.export_fonts(xex.parent, gmod / 'resource/fonts', report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t install the disc\'s Futura font ({error}); the text stays soft above 720p.')
        # The PlayStation button pictures, if a PS3 copy of the game is lying around.
        ps3 = ui.find_ps3(TOP)
        if ps3 is not None and (ui_folder / 'ui.json').is_file():
            try:
                report(f'Found a PS3 copy of Skate 3 in {ps3}')
                ui.export_ps3(engine_dir(), ps3, ui_folder, report)
            except Exception as error:
                traceback.print_exc()
                report(f'Couldn\'t read the PS3 copy\'s button art ({error}); the PlayStation buttons will be the mod\'s own drawn ones.')
        # An upscaled copy of the UI art, if one is lying around.
        pack = ui.find_hd(TOP)
        if pack is not None:
            try:
                report(f'Found the HD UI images in {pack}')
                ui.install_hd(pack, data / 'ui-hd', report)
            except Exception as error:
                traceback.print_exc()
                report(f'Couldn\'t install the HD UI images ({error}); the originals are used.')
        # The mod plays Half-Life 2 sounds without these, so a problem here
        # doesn't undo the rest.
        try:
            audio.install(xex.parent, gmod / 'sound/skate3', report,
                          collections=data / 'assets/private/stock/skater-collections.json')
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t install the skate sounds ({error}); the mod will use Half-Life 2 sounds.')
            warnings.append(f'The skate sounds weren\'t installed: {error}')
        # The unpacked and decoded audio the retail-sound engine plays from
        # (beta, a few GB). The sounds above stay the fallback.
        if audio_engine or os.environ.get('S3GM_AUDIO_ENGINE'):
            try:
                if not audio_cache.install(xex.parent, data / 'audio-cache',
                                           data / 'assets/private/stock/skater-collections.json', report):
                    warnings.append('Skate 3\'s sound engine is only partly ready (some sounds or tuning '
                                    'couldn\'t be prepared); see the setup log above.')
            except Exception as error:
                traceback.print_exc()
                report(f'Couldn\'t prepare the audio cache ({error}); the mod will use the sounds above.')
                warnings.append(f'Skate 3\'s sound engine isn\'t ready: {error}\n(the mod plays its own sounds instead)')
        # The park pieces and skateparks for the Skate 3 spawn tab; the rest
        # works without them.
        try:
            park.install(xex.parent, gmod, report)
        except Exception as error:
            traceback.print_exc()
            report(f'Couldn\'t read the park pieces ({error}); the Skate 3 spawn tab will be empty.')
            warnings.append(f'The park pieces weren\'t read: {error}')
    if with_addon and workshop_copy(gmod):
        report(WORKSHOP_NOTE)
    report(f'All set: S3GM {s3gm_version()} is installed. Start Garry\'s Mod, load a map and equip the Skateboard.'.replace('  ', ' '))
    return warnings


def run_task():
    """`--task <script> args`: the engine's converters run some steps as their
    own process, and in the packaged app that process is this executable."""
    script = Path(sys.argv[2])
    if not script.is_absolute():
        script = ROOT / script
    script = script.resolve()
    if not script.is_relative_to((ROOT / 'tools').resolve()):
        raise RuntimeError('Invalid conversion script')
    sys.path.insert(0, str(script.parent))
    sys.argv = [str(script), *sys.argv[3:]]
    runpy.run_path(str(script), run_name='__main__')


def self_test():
    """Imports everything the converters use, to prove the packaged app
    carries it. CI runs this; it needs no game data."""
    import importlib
    engine = engine_dir()
    sys.path.insert(0, str(engine / 'tools'))
    for name in converter_modules(engine):
        try:
            importlib.import_module(name)
        except ImportError as error:
            raise RuntimeError(f'{name}: {error}') from error
    if module_dir() is None:
        raise RuntimeError('skate modules missing')
    if addon_dir() is None:
        raise RuntimeError('Lua addon missing')
    vgmstream = audio.find_vgmstream()
    if vgmstream is None:
        raise RuntimeError('vgmstream-cli missing')
    audio.check(vgmstream)
    print(f'self-test ok: {len(converter_modules(engine))} converter modules')


def window(gmod, game=None, web=False):
    """Like the old setup app: the Garry's Mod folder and disc filled in as
    best we can, the player checks or changes them, then presses Install.
    The Tk window is the normal one. The browser page (setup_web.py, its own
    fonts and theme, so it never depends on the system's) is opt-in with --web
    or S3GM_WEB=1, and the way out when this Python has no Tk."""
    if not web and os.environ.get('S3GM_WEB') != '1':
        try:
            import tkinter  # noqa: F401
        except ImportError:
            web = True
    if web or os.environ.get('S3GM_WEB') == '1':
        import setup_web
        setup_web.serve(gmod, game, {'version': s3gm_version, 'garrysmod_in': garrysmod_in, 'install': install,
                                     'workshop_copy': workshop_copy, 'workshop_note': WORKSHOP_NOTE,
                                     'installed_files': installed_files, 'helper_cache': helper_cache,
                                     'uninstall': uninstall, 'uninstall_note': uninstall_note,
                                     'remove_cache_later': CACHE_LATER.set})
        return
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk
    version = s3gm_version()
    # Linux: this Tk can only draw the X server's own fonts, and after a
    # SteamOS/KDE update those are just bitmap ones; lend it the desktop's.
    import xfonts
    xfonts.install()
    root = tk.Tk()
    try:
        # A Tk built without Xft only lists the X server's fonts; take a readable one if it has it.
        from tkinter import font as tkfont
        have = {name.lower(): name for name in tkfont.families(root)}
        for wanted in ('dejavu sans', 'noto sans', 'liberation sans', 'helvetica', 'arial'):
            if wanted in have:
                for named in ('TkDefaultFont', 'TkTextFont', 'TkMenuFont', 'TkHeadingFont', 'TkCaptionFont'):
                    tkfont.nametofont(named).configure(family=have[wanted], size=10)
                break
        for wanted in ('dejavu sans mono', 'noto sans mono', 'liberation mono'):
            if wanted in have:
                tkfont.nametofont('TkFixedFont').configure(family=have[wanted], size=10)
                break
    except Exception:
        pass
    # How the window ended, for the launcher: 0 closes its terminal too, 1 (an
    # install that stopped with an error) keeps it open with the log.
    outcome = {'code': 0}
    root.title(f'S3GM {version} setup'.replace('  ', ' '))
    root.geometry('760x540')
    root.minsize(600, 440)
    frame = ttk.Frame(root, padding=20)
    frame.pack(fill='both', expand=True)
    try:
        # The heading in the window's own font (a plain 'TkDefaultFont' tuple would be a family of that name).
        from tkinter import font as tkfont
        heading = tkfont.nametofont('TkDefaultFont').copy()
        heading.configure(size=18, weight='bold')
    except Exception:
        heading = ('TkDefaultFont', 18, 'bold')
    ttk.Label(frame, text=f'S3GM {version}'.strip(), font=heading).pack(anchor='w')
    ttk.Label(frame, justify='left', wraplength=680, text=(
        'Check your Garry\'s Mod folder and your own Skate 3 (Xbox 360) disc image below, then press Install. '
        'Setup installs the S3GM addon and skate engine and converts what it needs from your disc. '
        'The first time takes a few minutes.')).pack(anchor='w', pady=(6, 12))

    target = tk.StringVar(value=str(gmod) if gmod else '')
    disc = tk.StringVar(value=str(game) if game else '')

    def row(label, variable, browse):
        ttk.Label(frame, text=label).pack(anchor='w', pady=(6, 0))
        line = ttk.Frame(frame)
        line.pack(fill='x')
        ttk.Entry(line, textvariable=variable).pack(side='left', fill='x', expand=True, padx=(0, 6))
        ttk.Button(line, text='Browse...', command=browse).pack(side='left')

    def browse_gmod():
        picked = filedialog.askdirectory(parent=root, title='Select the garrysmod folder (inside GarrysMod)',
                                         initialdir=target.get() or None)
        if picked:
            target.set(str(garrysmod_in(picked) or picked))

    def browse_disc():
        picked = filedialog.askopenfilename(parent=root, title='Select your Skate 3 disc image (.iso) or default.xex',
                                            filetypes=[('Skate 3', '*.iso *.ISO *.xex'), ('All files', '*')])
        if picked:
            disc.set(picked)
    row('Your garrysmod folder (lowercase, the one INSIDE GarrysMod: .../steamapps/common/GarrysMod/garrysmod)',
        target, browse_gmod)
    row('Your Skate 3 disc image (.iso), or default.xex in an extracted copy', disc, browse_disc)

    # On for the test builds: the retail-sound engine needs the cache, and
    # the old sounds stay as the fallback either way.
    engine = tk.BooleanVar(value=True)
    ttk.Checkbutton(frame, variable=engine, text=(
        'Skate 3\'s own sound engine (beta): also prepare its sounds from your disc. '
        'Needs a few GB of free space and a few more minutes.')).pack(anchor='w', pady=(12, 0))

    # Above the log, so a short window can't push it out of sight. Uninstall
    # sits at the far end, away from Install.
    actions = ttk.Frame(frame)
    actions.pack(fill='x', pady=(14, 0))
    button = ttk.Button(actions, text='Install')
    button.pack(side='left')
    remove = ttk.Button(actions, text='Uninstall...')
    remove.pack(side='right')
    log = tk.Text(frame, height=10, state='disabled', wrap='word')
    log.pack(fill='both', expand=True, pady=12)
    progress = ttk.Progressbar(frame, mode='indeterminate')
    progress.pack(fill='x')
    messages = queue.Queue()

    def say(text):
        log.configure(state='normal')
        log.insert('end', text + '\n')
        log.see('end')
        log.configure(state='disabled')

    def start():
        folder = garrysmod_in(target.get().strip().strip('"')) if target.get().strip() else None
        if folder is None:
            messagebox.showerror('S3GM setup', 'There\'s no Garry\'s Mod in that folder. '
                                 'Press Browse and pick the garrysmod folder inside GarrysMod.')
            return
        target.set(str(folder))
        picked = disc.get().strip().strip('"')
        if not picked or not Path(picked).exists():
            messagebox.showerror('S3GM setup', 'Press Browse and pick your Skate 3 disc image (.iso) or default.xex.')
            return
        wants_engine = engine.get()
        button.configure(state='disabled')
        remove.configure(state='disabled')
        progress.start()

        def work():
            try:
                problems = install(picked, folder, lambda text: messages.put(('log', text)), audio_engine=wants_engine)
                messages.put(('done', problems))
            except Exception as error:
                traceback.print_exc()
                messages.put(('error', str(error)))
        threading.Thread(target=work, daemon=True).start()

    def ask_uninstall():
        """Lists exactly what Uninstall removes from the picked garrysmod
        folder, with a box for setup's own downloads, and asks first."""
        folder = garrysmod_in(target.get().strip().strip('"')) if target.get().strip() else None
        if folder is None:
            messagebox.showerror('S3GM setup', 'There\'s no Garry\'s Mod in that folder. '
                                 'Press Browse and pick the garrysmod folder S3GM is installed in.')
            return
        target.set(str(folder))
        items = installed_files(folder)
        cache = helper_cache()
        if not items and not cache.is_dir():
            messagebox.showinfo('S3GM setup', f'S3GM isn\'t installed in {folder}, so there\'s nothing to remove.')
            return
        box = tk.Toplevel(root)
        box.title('Uninstall S3GM')
        box.transient(root)
        box.resizable(False, False)
        body = ttk.Frame(box, padding=20)
        body.pack(fill='both', expand=True)
        if items:
            listed = '\n'.join('   ' + str(p.relative_to(folder)).replace('\\', '/') for p in items)
            text = (f'This deletes S3GM from {folder}:\n\n{listed}\n\n'
                    'That\'s the addon, the skate module, what setup converted from your disc, and your S3GM '
                    'settings and Surface tool map flags. Nothing else in Garry\'s Mod is touched. Close Garry\'s Mod first.')
        else:
            text = f'Nothing of S3GM\'s is left in {folder}.'
        ttk.Label(body, text=text, justify='left', wraplength=520).pack(anchor='w')
        also = tk.BooleanVar(value=False)
        if cache.is_dir():
            # A ttk check box can't wrap its text, so the details go under it.
            ttk.Checkbutton(body, variable=also, text='Also delete setup\'s own downloads').pack(anchor='w', pady=(12, 0))
            ttk.Label(body, justify='left', wraplength=500, text=(
                f'Python, the engine\'s converters and vgmstream, in {cache}. '
                'Installing again downloads them again.')).pack(anchor='w', padx=(22, 0))
        buttons = ttk.Frame(body)
        buttons.pack(fill='x', pady=(16, 0))

        def go():
            drop_cache = also.get()
            box.destroy()
            if not items and not drop_cache:
                return
            if drop_cache:
                CACHE_LATER.set()
            button.configure(state='disabled')
            remove.configure(state='disabled')
            progress.start()

            def work():
                try:
                    problems = uninstall(folder, lambda text: messages.put(('log', text)))
                    messages.put(('uninstalled', (folder, problems, drop_cache)))
                except Exception as error:
                    traceback.print_exc()
                    messages.put(('error', str(error)))
            threading.Thread(target=work, daemon=True).start()
        ok = ttk.Button(buttons, text='Uninstall', command=go)
        ok.pack(side='right')
        ttk.Button(buttons, text='Cancel', command=box.destroy).pack(side='right', padx=(0, 8))
        box.bind('<Escape>', lambda _: box.destroy())
        box.update_idletasks()
        x = root.winfo_rootx() + (root.winfo_width() - box.winfo_reqwidth()) // 2
        y = root.winfo_rooty() + (root.winfo_height() - box.winfo_reqheight()) // 3
        box.geometry(f'+{max(x, 0)}+{max(y, 0)}')
        # Cancel is the safe default: Return doesn't delete anything.
        box.grab_set()

    def finished(text):
        """The "All set" box: Finish closes the setup and its terminal window."""
        box = tk.Toplevel(root)
        box.title('S3GM setup')
        box.transient(root)
        box.resizable(False, False)
        body = ttk.Frame(box, padding=20)
        body.pack(fill='both', expand=True)
        ttk.Label(body, text=text, justify='left', wraplength=460).pack(anchor='w')
        buttons = ttk.Frame(body)
        buttons.pack(fill='x', pady=(16, 0))
        finish = ttk.Button(buttons, text='Finish', command=root.destroy)
        finish.pack(side='right')
        ttk.Button(buttons, text='Back to setup', command=box.destroy).pack(side='right', padx=(0, 8))
        box.bind('<Return>', lambda _: root.destroy())
        box.bind('<Escape>', lambda _: box.destroy())
        box.update_idletasks()
        x = root.winfo_rootx() + (root.winfo_width() - box.winfo_reqwidth()) // 2
        y = root.winfo_rooty() + (root.winfo_height() - box.winfo_reqheight()) // 3
        box.geometry(f'+{max(x, 0)}+{max(y, 0)}')
        finish.focus_set()
        box.grab_set()

    def poll():
        while not messages.empty():
            kind, text = messages.get()
            if kind == 'log':
                say(text)
            else:
                progress.stop()
                button.configure(state='normal')
                remove.configure(state='normal')
                if kind == 'uninstalled':
                    folder, problems, cache = text
                    outcome['code'] = 0
                    finished(uninstall_note(folder, problems, cache))
                elif kind == 'done':
                    if text:
                        # A step that was skipped must not hide in the log.
                        messagebox.showwarning('S3GM setup', 'Installed, but not everything worked:\n\n'
                                               + '\n\n'.join(text))
                    outcome['code'] = 0
                    note = '\n\n' + WORKSHOP_NOTE if workshop_copy(target.get()) else ''
                    finished(f'All set! S3GM {version} is installed.'.replace('  ', ' ') +
                             '\n\nStart Garry\'s Mod, load a map and equip the Skateboard '
                             '(spawn menu > Weapons > Skate 3).' + note)
                else:
                    outcome['code'] = 1
                    say('ERROR: ' + text)
                    messagebox.showerror('S3GM setup', text)
        root.after(100, poll)

    button.configure(command=start)
    remove.configure(command=ask_uninstall)
    if not gmod:
        say('Garry\'s Mod wasn\'t found automatically. Press Browse next to it to pick its garrysmod folder.')
    poll()
    root.mainloop()
    return outcome['code']


def main():
    if len(sys.argv) > 2 and sys.argv[1] == '--task':
        run_task()
        return 0
    relaunched = relaunch()
    if relaunched is not None:
        return relaunched
    parser = argparse.ArgumentParser(description='S3GM setup')
    parser.add_argument('--game', type=Path, help='your Skate 3 disc image (.iso) or extracted default.xex')
    parser.add_argument('--gmod', type=Path, help='the garrysmod folder (found automatically if left out)')
    parser.add_argument('--window', action='store_true', help='show the setup window, filled in with --game and --gmod')
    parser.add_argument('--web', action='store_true', help='show the setup window as a page in the browser instead of the Tk window')
    parser.add_argument('--no-addon', action='store_true',
                        help='don\'t install the Lua addon (removes an old copy, so the Workshop one loads)')
    # The addon is always installed now; kept so old command lines still work.
    parser.add_argument('--with-addon', action='store_true', help=argparse.SUPPRESS)
    # On by default for the test builds; the old sounds stay as the fallback either way.
    parser.add_argument('--audio-engine', action='store_true', default=True,
                        help='BETA: also prepare the audio cache the retail-sound engine plays from (a few GB); on by default')
    parser.add_argument('--no-audio-engine', action='store_true',
                        help='skip the audio cache the retail-sound engine plays from')
    parser.add_argument('--self-test', action='store_true', help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if args.gmod is not None:
        gmod = garrysmod_in(args.gmod)
        if gmod is None and (args.window or args.game is None):
            gmod = find_gmod()
        elif gmod is None:
            print(f"error: no Garry's Mod found in {args.gmod}; pick the garrysmod folder inside GarrysMod", file=sys.stderr)
            return 2
    else:
        gmod = find_gmod()
    if args.window or args.game is None:
        code = window(gmod, args.game, args.web) or 0
        # Uninstall's "also delete setup's downloads", now nothing runs from there.
        if CACHE_LATER.is_set():
            remove_cache(lambda text: print(text, flush=True))
        return code
    if gmod is None:
        print('error: Garry\'s Mod not found; pass --gmod <garrysmod folder>', file=sys.stderr)
        return 2
    try:
        problems = install(args.game, gmod, lambda text: print(text, flush=True), not args.no_addon, not args.no_audio_engine)
        if problems:
            print('\nInstalled, but not everything worked:', file=sys.stderr)
            for problem in problems:
                print(' - ' + problem, file=sys.stderr)
    except Exception as error:
        traceback.print_exc()
        print(f'error: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
