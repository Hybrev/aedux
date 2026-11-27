#ifndef RUNNER_EXTEND_SETUP_H_
#define RUNNER_EXTEND_SETUP_H_

#include <windows.h>

namespace aedux {
bool ExtendSetupHelperPresent();
bool ExtendSetupRestartPending();
DWORD RunExtendSetup(HWND owner);
}  // namespace aedux

#endif
