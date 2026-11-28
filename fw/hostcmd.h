// The command protocol of the Mac/Linux loader on the UART. It is the fallback when the card
// cannot be booted, and a development tool: it can send a bitstream and a program without touching the card.
#ifndef HOSTCMD_H
#define HOSTCMD_H

void crc_init(void);
void host_command_loop(void (*start)(void));      // never returns; "start" runs when the host sends the start command

#endif
