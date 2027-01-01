/*
	SourcePawn is Copyright (C) 2006-2015 AlliedModders LLC.  All rights reserved.
	SourceMod is Copyright (C) 2006-2015 AlliedModders LLC.  All rights reserved.
	Pawn and SMALL are Copyright (C) 1997-2015 ITB CompuPhase.
	Source is Copyright (C) Valve Corporation.
	All trademarks are property of their respective owners.

	This program is free software: you can redistribute it and/or modify it
	under the terms of the GNU General Public License as published by the
	Free Software Foundation, either version 3 of the License, or (at your
	option) any later version.

	This program is distributed in the hope that it will be useful, but
	WITHOUT ANY WARRANTY; without even the implied warranty of
	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
	General Public License for more details.

	You should have received a copy of the GNU General Public License along
	with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>
#include <sourcescramble>

#define GAMEDATA_FILE		"l4d2_slowdown_control"
#define KEY_WATER			"CDirector::Update::WaterSlowsMovement"
#define KEY_RUN_SPEED		"CTerrorPlayer::GetRunTopSpeed"
#define KEY_CROUCH_SPEED	"CTerrorPlayer::GetCrouchTopSpeed"
#define CROUCH_TRIGGER_NAME	"l4d2_slowdown_crouch_speed"

#define SURVIVOR_RUN_SPEED	220.0
#define TANK_CHECK_DELAY	0.1

#define TEAM_SURVIVOR		2
#define TEAM_INFECTED		3
#define CLASS_TANK			8

enum struct GunSlowdown
{
	ConVar hPercent;
	float fMinDamage;
	float fMaxDamage;
	bool bQuadratic;
}

ConVar
	g_hCvarGunfireSI,
	g_hCvarGunfireTank,
	g_hCvarWaterTank,
	g_hCvarWaterSurvivors,
	g_hCvarWaterDuringTank,
	g_hCvarCrouchMod;

DynamicDetour
	g_hDetourRunSpeed,
	g_hDetourCrouchSpeed;

MemoryPatch
	g_hPatchWater;

StringMap
	g_hGuns;

int
	g_iOff_WaterLevel;

float
	g_fWaterSpeedSurvivor,
	g_fWaterSpeedTank,
	g_fCrouchMod;

bool
	g_bLateLoad,
	g_bTankInPlay,
	g_bCrouchTriggers,
	g_bInCrouchTrigger[MAXPLAYERS + 1],
	g_bRunSpeedDetoured,
	g_bCrouchSpeedDetoured;

public Plugin myinfo =
{
	name = "L4D2 Slowdown Control",
	author = "Visor, Sir, darkid, Forgetest, A1m`, Derpduck",
	description = "Manages the water/gunfire slowdown for both teams and the crouch speed inside map triggers",
	version = "3.0",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
};

public APLRes AskPluginLoad2(Handle hMyself, bool bLate, char[] sError, int iErrMax)
{
	g_bLateLoad = bLate;
	return APLRes_Success;
}

public void OnPluginStart()
{
	LoadGameData();

	g_hCvarGunfireSI = CreateConVar("l4d2_slowdown_gunfire_si", "0.0", "Maximum slowdown from gunfire for SI (-1: native slowdown; 0.0: No slowdown, 0.01-1.0: 1%-100% slowdown)", _, true, -1.0, true, 1.0);
	g_hCvarGunfireTank = CreateConVar("l4d2_slowdown_gunfire_tank", "0.2", "Maximum slowdown from gunfire for the Tank (-1: native slowdown; 0.0: No slowdown, 0.01-1.0: 1%-100% slowdown)", _, true, -1.0, true, 1.0);
	g_hCvarWaterTank = CreateConVar("l4d2_slowdown_water_tank", "-1", "Tank speed in the water (-1 or 0: game default, water doesn't slow the Tank; any other value: that speed)", _, true, -1.0);
	g_hCvarWaterSurvivors = CreateConVar("l4d2_slowdown_water_survivors", "-1", "Survivor speed in the water outside of Tank fights (-1: ignore setting; 0 or 220: no water slowdown; any other value: that speed for a healthy Survivor)", _, true, -1.0);
	g_hCvarWaterDuringTank = CreateConVar("l4d2_slowdown_water_survivors_during_tank", "0", "Survivor speed in the water during Tank fights (0: ignore setting; 220: no water slowdown; any other value: that speed for a healthy Survivor)", _, true, 0.0);
	g_hCvarCrouchMod = CreateConVar("l4d2_slowdown_crouch_speed_mod", "1.0", "Modifier of player crouch speed when inside a designated trigger, 75 is the default for everyone (1: default speed)", _, true, 0.0);

	g_hGuns = new StringMap();
	AddGun("pistol", "l4d2_slowdown_pistol_percent", "0.0", "Pistols", 9.0, 32.0, false);
	AddGun("pistol_magnum", "l4d2_slowdown_deagle_percent", "0.1", "Deagles", 19.0, 78.0, false);
	AddGun("smg", "l4d2_slowdown_uzi_percent", "0.8", "Unsilenced uzis", 9.0, 19.0, true);
	AddGun("smg_silenced", "l4d2_slowdown_mac_percent", "0.8", "Silenced Uzis", 0.0, 24.0, true);
	AddGun("rifle_ak47", "l4d2_slowdown_ak_percent", "0.8", "AKs", 0.0, 57.0, true);
	AddGun("rifle", "l4d2_slowdown_m4_percent", "0.8", "M4s", 0.0, 32.0, true);
	AddGun("rifle_desert", "l4d2_slowdown_scar_percent", "0.8", "Scars", 1.0, 43.0, true);
	AddGun("pumpshotgun", "l4d2_slowdown_pump_percent", "0.5", "Pump Shotguns", 2.0, 13.0, true);
	AddGun("shotgun_chrome", "l4d2_slowdown_chrome_percent", "0.5", "Chrome Shotguns", 2.0, 15.0, true);
	AddGun("autoshotgun", "l4d2_slowdown_auto_percent", "0.5", "Auto Shotguns", 2.0, 19.0, true);
	AddGun("shotgun_spas", "l4d2_slowdown_auto_percent", "0.5", "Auto Shotguns", 3.0, 23.0, true);
	AddGun("hunting_rifle", "l4d2_slowdown_rifle_percent", "0.1", "Hunting Rifles", 90.0, 90.0, false);
	AddGun("sniper_scout", "l4d2_slowdown_scout_percent", "0.1", "Scouts", 90.0, 90.0, false);
	AddGun("sniper_military", "l4d2_slowdown_military_percent", "0.1", "Military Rifles", 90.0, 90.0, false);

	g_hCvarWaterTank.AddChangeHook(CvarChanged_Speed);
	g_hCvarWaterSurvivors.AddChangeHook(CvarChanged_Speed);
	g_hCvarWaterDuringTank.AddChangeHook(CvarChanged_Speed);
	g_hCvarCrouchMod.AddChangeHook(CvarChanged_Speed);

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("tank_spawn", Event_TankSpawn, EventHookMode_PostNoCopy);
	HookEvent("player_death", Event_PlayerGone);
	HookEvent("player_disconnect", Event_PlayerGone);
	HookEvent("player_hurt", Event_PlayerHurt);

	if (g_bLateLoad)
	{
		g_bTankInPlay = IsAnyTankAlive();
		HookCrouchTriggers();
	}

	ApplySpeeds();
}

public void OnPluginEnd()
{
	// The Director puts the map's own water setting back on its next tick.
	g_hPatchWater.Disable();
	SetDetour(g_hDetourRunSpeed, DTR_GetRunTopSpeed_Post, g_bRunSpeedDetoured, false);
	SetDetour(g_hDetourCrouchSpeed, DTR_GetCrouchTopSpeed_Post, g_bCrouchSpeedDetoured, false);
}

void CvarChanged_Speed(ConVar convar, const char[] sOldValue, const char[] sNewValue)
{
	ApplySpeeds();
}

void Event_RoundStart(Event event, const char[] sName, bool bDontBroadcast)
{
	g_bTankInPlay = false;
	HookCrouchTriggers();
	ApplySpeeds();
}

// Also fires when a player or a bot takes over a Tank.
void Event_TankSpawn(Event event, const char[] sName, bool bDontBroadcast)
{
	if (!g_bTankInPlay)
		SetTankInPlay(true, "\x05Water Slowdown\x01 has been reduced while Tank is in play.");
}

/*
	player_disconnect covers a Tank that is kicked instead of killed (confogl_remove_escape_tank).
	The delay lets the bot or player that takes over from a leaving Tank spawn first.
*/
void Event_PlayerGone(Event event, const char[] sName, bool bDontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (client && IsTank(client))
		CreateTimer(TANK_CHECK_DELAY, Timer_CheckTank, _, TIMER_FLAG_NO_MAPCHANGE);
}

Action Timer_CheckTank(Handle hTimer)
{
	if (g_bTankInPlay && !IsAnyTankAlive())
		SetTankInPlay(false, "\x05Water Slowdown\x01 has been restored to normal.");

	return Plugin_Stop;
}

void SetTankInPlay(bool bInPlay, const char[] sMessage)
{
	g_bTankInPlay = bInPlay;
	ApplySpeeds();

	// Outside of a Tank fight, 0 means the same speed as 220 and -1 means the game's own water slowdown.
	float fNormal = g_hCvarWaterSurvivors.FloatValue;
	if (fNormal == 0.0)
		fNormal = SURVIVOR_RUN_SPEED;

	float fDuringTank = g_hCvarWaterDuringTank.FloatValue;
	if (fDuringTank > 0.0 && fDuringTank != fNormal)
		PrintToChatAll(sMessage);
}

void ApplySpeeds()
{
	float fSpeed = g_bTankInPlay ? g_hCvarWaterDuringTank.FloatValue : g_hCvarWaterSurvivors.FloatValue;

	// 0 leaves the water to the game during a Tank fight, but turns the slowdown off outside of one.
	if (g_bTankInPlay ? fSpeed > 0.0 : fSpeed >= 0.0)
		g_hPatchWater.Enable();
	else
		g_hPatchWater.Disable();

	g_fWaterSpeedSurvivor = fSpeed > 0.0 ? fSpeed : SURVIVOR_RUN_SPEED;
	g_fWaterSpeedTank = g_hCvarWaterTank.FloatValue;
	g_fCrouchMod = g_hCvarCrouchMod.FloatValue;

	SetDetour(g_hDetourRunSpeed, DTR_GetRunTopSpeed_Post, g_bRunSpeedDetoured, g_fWaterSpeedSurvivor != SURVIVOR_RUN_SPEED || g_fWaterSpeedTank > 0.0);
	SetDetour(g_hDetourCrouchSpeed, DTR_GetCrouchTopSpeed_Post, g_bCrouchSpeedDetoured, g_bCrouchTriggers && g_fCrouchMod != 1.0);
}

MRESReturn DTR_GetRunTopSpeed_Post(int client, DHookReturn hReturn)
{
	if (!IsClientInGame(client) || !GetEntData(client, g_iOff_WaterLevel, 1))
		return MRES_Ignored;

	if (GetClientTeam(client) == TEAM_SURVIVOR)
	{
		// Every other state (limping, scoped, adrenaline, etc.) has its own speed, except a jockeyed Survivor at full health
		if (view_as<float>(hReturn.Value) != SURVIVOR_RUN_SPEED || GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") != -1)
			return MRES_Ignored;

		hReturn.Value = g_fWaterSpeedSurvivor;
		return MRES_Override;
	}

	if (g_fWaterSpeedTank > 0.0 && IsTank(client))
	{
		hReturn.Value = g_fWaterSpeedTank;
		return MRES_Override;
	}

	return MRES_Ignored;
}

MRESReturn DTR_GetCrouchTopSpeed_Post(int client, DHookReturn hReturn)
{
	if (!g_bInCrouchTrigger[client] || !IsClientInGame(client) || !(GetEntityFlags(client) & FL_ONGROUND))
		return MRES_Ignored;

	hReturn.Value = view_as<float>(hReturn.Value) * g_fCrouchMod;
	return MRES_Override;
}

void HookCrouchTriggers()
{
	g_bCrouchTriggers = false;

	for (int i = 1; i <= MaxClients; i++)
	{
		g_bInCrouchTrigger[i] = false;
	}

	int entity = -1;
	char sTargetName[64];

	while ((entity = FindEntityByClassname(entity, "trigger_multiple")) != -1)
	{
		GetEntPropString(entity, Prop_Data, "m_iName", sTargetName, sizeof(sTargetName));

		if (!StrEqual(sTargetName, CROUCH_TRIGGER_NAME, false))
			continue;

		HookSingleEntityOutput(entity, "OnStartTouch", Output_CrouchTrigger);
		HookSingleEntityOutput(entity, "OnEndTouch", Output_CrouchTrigger);
		g_bCrouchTriggers = true;
	}
}

void Output_CrouchTrigger(const char[] sOutput, int caller, int activator, float fDelay)
{
	if (0 < activator <= MaxClients)
		g_bInCrouchTrigger[activator] = StrEqual(sOutput, "OnStartTouch");
}

void Event_PlayerHurt(Event event, const char[] sName, bool bDontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (!client || GetClientTeam(client) != TEAM_INFECTED)
		return;

	float fMaxSlowdown = IsTank(client) ? g_hCvarGunfireTank.FloatValue : g_hCvarGunfireSI.FloatValue;

	if (fMaxSlowdown < 0.0)
		return;

	float fModifier = 1.0;

	if (fMaxSlowdown > 0.0)
	{
		char sWeapon[32];
		event.GetString("weapon", sWeapon, sizeof(sWeapon));

		// Anything that isn't in the list, melee included, doesn't slow.
		GunSlowdown gun;
		if (g_hGuns.GetArray(sWeapon, gun, sizeof(gun)))
			fModifier -= gun.hPercent.FloatValue * GetDamageScale(gun, float(event.GetInt("dmg_health"))) * fMaxSlowdown;

		/*
			The *_percent cvars have no upper limit. A negative modifier gives a negative top speed, which
			turns a standing player's velocity into NaN. At 0 the player stops and recovers 1/3 per second.
		*/
		if (fModifier < 0.0)
			fModifier = 0.0;
	}

	SetEntPropFloat(client, Prop_Send, "m_flVelocityModifier", fModifier);
}

// 0.0 at the gun's minimum damage, 1.0 at its maximum.
float GetDamageScale(const GunSlowdown gun, float fDamage)
{
	if (fDamage >= gun.fMaxDamage)
		return 1.0;

	if (fDamage <= gun.fMinDamage)
		return 0.0;

	if (gun.bQuadratic)
		return (fDamage * fDamage - gun.fMinDamage * gun.fMinDamage) / (gun.fMaxDamage * gun.fMaxDamage - gun.fMinDamage * gun.fMinDamage);

	return (fDamage - gun.fMinDamage) / (gun.fMaxDamage - gun.fMinDamage);
}

void AddGun(const char[] sWeapon, const char[] sCvar, const char[] sDefault, const char[] sLabel, float fMinDamage, float fMaxDamage, bool bQuadratic)
{
	char sDescription[128];
	FormatEx(sDescription, sizeof(sDescription), "%s causes this much slowdown * l4d2_slowdown_gunfire at maximum damage.", sLabel);

	GunSlowdown gun;
	gun.hPercent = CreateConVar(sCvar, sDefault, sDescription);
	gun.fMinDamage = fMinDamage;
	gun.fMaxDamage = fMaxDamage;
	gun.bQuadratic = bQuadratic;
	g_hGuns.SetArray(sWeapon, gun, sizeof(gun));
}

bool IsAnyTankAlive()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsTank(i) && IsPlayerAlive(i))
			return true;
	}

	return false;
}

bool IsTank(int client)
{
	return IsClientInGame(client) && GetClientTeam(client) == TEAM_INFECTED && GetEntProp(client, Prop_Send, "m_zombieClass") == CLASS_TANK;
}

void SetDetour(DynamicDetour hDetour, DHookCallback fnCallback, bool &bDetoured, bool bEnable)
{
	if (bEnable == bDetoured)
		return;

	bDetoured = bEnable;

	if (bEnable)
		hDetour.Enable(Hook_Post, fnCallback);
	else
		hDetour.Disable(Hook_Post, fnCallback);
}

void LoadGameData()
{
	GameData hGameData = new GameData(GAMEDATA_FILE);

	g_hPatchWater = MemoryPatch.CreateFromConf(hGameData, KEY_WATER);
	if (g_hPatchWater == null || !g_hPatchWater.Validate())
		SetFailState("Failed to validate patch \"" ... KEY_WATER ... "\"");

	g_hDetourRunSpeed = DynamicDetour.FromConf(hGameData, KEY_RUN_SPEED);
	if (g_hDetourRunSpeed == null)
		SetFailState("Missing detour \"" ... KEY_RUN_SPEED ... "\"");

	g_hDetourCrouchSpeed = DynamicDetour.FromConf(hGameData, KEY_CROUCH_SPEED);
	if (g_hDetourCrouchSpeed == null)
		SetFailState("Missing detour \"" ... KEY_CROUCH_SPEED ... "\"");

	delete hGameData;

	g_iOff_WaterLevel = FindSendPropInfo("CTerrorPlayer", "m_nWaterLevel");
	if (g_iOff_WaterLevel <= 0)
		SetFailState("Missing netprop \"CTerrorPlayer::m_nWaterLevel\"");
}
