// The program a player starts (ADR 0021 §7, Windows and Linux): starts versions/<build>/ of its
// own folder with the same arguments, waits for it and passes the exit code on. No window, no
// network, never writes. The build comes from state.json; if that is missing, broken or names a
// version that is not there, the newest complete version is taken.

#include "state.h"

#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <system_error>

#ifdef _WIN32
#include <windows.h>
#else
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
#endif

namespace fs = std::filesystem;

namespace {

#ifdef _WIN32
const char GAME[] = "omniabus-game.exe";
const char LIBRARY[] = ".dll";
#else
const char GAME[] = "omniabus-game";
const char LIBRARY[] = ".so";
#endif
const int EXIT_NO_GAME = 70;

// A version counts only with all its parts. install.json is the last file of a package, so an
// archive that was not unpacked to its end has none; the extension library is a favourite of virus scanners.
bool complete(const fs::path &version) {
	std::error_code ec;
	for (const char *name : {GAME, "omniabus-game.pck", "install.json"}) {
		if (!fs::is_regular_file(version / name, ec)) {
			return false;
		}
	}
	for (fs::directory_iterator it(version, ec), end; !ec && it != end; it.increment(ec)) {
		if (it->path().extension() == LIBRARY) {
			return true;
		}
	}
	return false;
}

fs::path find_game(const fs::path &root) {
	std::ifstream in(root / "state.json", std::ios::binary);
	const std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	const long long wanted = omnia::launcher::current_build(text);
	const fs::path versions = root / "versions";
	if (wanted > 0 && complete(versions / std::to_string(wanted))) {
		return versions / std::to_string(wanted) / GAME;
	}
	long long best = -1;
	std::error_code ec;
	for (fs::directory_iterator it(versions, ec), end; !ec && it != end; it.increment(ec)) {
		// u8string: string() throws on Windows for names outside the system's code page.
		const auto name = it->path().filename().u8string();
		const long long build = omnia::launcher::build_of_folder(std::string(name.begin(), name.end()));
		if (build > best && complete(it->path())) {
			best = build;
		}
	}
	return best > 0 ? versions / std::to_string(best) / GAME : fs::path();
}

} // namespace

#ifdef _WIN32

namespace {

int fail(const wchar_t *text) {
	MessageBoxW(nullptr, text, L"OmniaBus", MB_OK | MB_ICONERROR);
	return EXIT_NO_GAME;
}

// The command line after the program name, unchanged (the quoting rule of the name itself has
// no escapes).
const wchar_t *arguments() {
	const wchar_t *p = GetCommandLineW();
	bool quoted = false;
	while (*p && (quoted || (*p != L' ' && *p != L'\t'))) {
		quoted ^= *p == L'"';
		++p;
	}
	return p;
}

fs::path own_path() {
	std::wstring buffer(32768, L'\0');
	buffer.resize(GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size())));
	return buffer;
}

} // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
	const fs::path game = find_game(own_path().parent_path());
	if (game.empty()) {
		return fail(L"Das Spiel wurde nicht gefunden oder ist unvollständig.\n\nBitte das ganze Archiv neu entpacken und OmniaBus.exe im "
					L"entpackten Ordner starten.");
	}
	std::wstring command = L"\"" + game.wstring() + L"\"" + arguments();
	STARTUPINFOW si{};
	si.cb = sizeof(si);
	si.dwFlags = STARTF_USESTDHANDLES;
	si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
	si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
	si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
	PROCESS_INFORMATION pi{};
	if (!CreateProcessW(game.c_str(), command.data(), nullptr, nullptr, TRUE, 0, nullptr, nullptr, &si, &pi)) {
		const std::wstring text = L"Das Spiel lässt sich nicht starten (Fehler " + std::to_wstring(GetLastError()) +
				L").\n\n" + game.wstring();
		return fail(text.c_str());
	}
	CloseHandle(pi.hThread);
	WaitForSingleObject(pi.hProcess, INFINITE);
	DWORD code = EXIT_NO_GAME;
	GetExitCodeProcess(pi.hProcess, &code);
	CloseHandle(pi.hProcess);
	return static_cast<int>(code);
}

#else

namespace {

volatile sig_atomic_t child = 0;

// Started from a file manager nobody sees stderr: ask the desktop for a message box as well.
int fail(const std::string &text) {
	std::fprintf(stderr, "OmniaBus: %s\n", text.c_str());
	if (isatty(STDERR_FILENO) || (!std::getenv("DISPLAY") && !std::getenv("WAYLAND_DISPLAY"))) {
		return EXIT_NO_GAME;
	}
	const char *t = text.c_str();
	const char *boxes[][6] = {{"zenity", "--error", "--no-markup", "--text", t, nullptr},
		{"kdialog", "--error", t, nullptr}, {"xmessage", t, nullptr}};
	for (const auto &box : boxes) {
		pid_t pid = 0;
		if (posix_spawnp(&pid, box[0], nullptr, nullptr, const_cast<char *const *>(box), environ) == 0) {
			waitpid(pid, nullptr, 0);
			break;
		}
	}
	return EXIT_NO_GAME;
}

// "kill <launcher>" means the game.
void forward(int sig) {
	if (child > 0) {
		kill(child, sig);
	}
}

} // namespace

int main(int, char **argv) {
	std::error_code ec;
	const fs::path self = fs::read_symlink("/proc/self/exe", ec);
	const fs::path game = ec ? fs::path() : find_game(self.parent_path());
	if (game.empty()) {
		return fail("Das Spiel wurde nicht gefunden oder ist unvollständig. Bitte das ganze Archiv neu entpacken.");
	}
	std::string path = game.string();
	argv[0] = path.data();
	// Signals wait until the game's pid is known: one that came in between would end only this program.
	sigset_t held, before;
	sigemptyset(&held);
	for (int sig : {SIGTERM, SIGHUP, SIGINT}) {
		sigaddset(&held, sig);
	}
	sigprocmask(SIG_BLOCK, &held, &before);
	posix_spawnattr_t attr;
	posix_spawnattr_init(&attr);
	posix_spawnattr_setsigmask(&attr, &before);
	posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK);
	pid_t pid = 0;
	const int err = posix_spawn(&pid, path.c_str(), nullptr, &attr, argv, environ);
	if (err != 0) {
		sigprocmask(SIG_SETMASK, &before, nullptr);
		return fail(path + (err == EACCES ? " ist nicht ausführbar. Bitte das Archiv mit einem anderen Programm neu entpacken."
										  : " lässt sich nicht starten: " + std::string(std::strerror(err)) + "."));
	}
	child = pid;
	std::signal(SIGTERM, forward);
	std::signal(SIGHUP, forward);
	std::signal(SIGINT, SIG_IGN); // Ctrl+C reaches the game by itself
	sigprocmask(SIG_SETMASK, &before, nullptr);
	int status = 0;
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR) {
			return EXIT_NO_GAME;
		}
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

#endif
