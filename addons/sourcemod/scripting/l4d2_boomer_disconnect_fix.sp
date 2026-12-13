#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

public Plugin myinfo =
{
    name = "L4D2 Boomer Disconnect Fix",
    author = "sheo",
    description = "Prevent a disconnecting Boomer from splashing Survivors.",
    version = "1.0"
};

public void OnClientDisconnect(int client)
{
    if (!IsClientInGame(client) || (GetEntityFlags(client) & FL_FAKECLIENT) || !IsPlayerAlive(client))
        return;

    if (L4D_GetClientTeam(client) != L4DTeam_Infected || L4D_IsPlayerGhost(client))
        return;

    // Suicide now, before the game replaces the player and kills the bot as a separate entity.
    if (L4D2_GetPlayerZombieClass(client) == L4D2ZombieClass_Boomer && L4D_HasPlayerControlledZombies())
        ForcePlayerSuicide(client);
}
