#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdkhooks>

public Plugin myinfo =
{
	name = "L4D2 Fix Invisible Spit",
	author = "Jahze, Forgetest",
	description = "Fixes invisible puddles",
	version = "2.0",
	url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (classname[0] == 'i'
	 && classname[1] == 'n'
	 && (!strcmp(classname, "inferno") || !strcmp(classname, "insect_swarm")))
	{
		SDKHook(entity, SDKHook_SpawnPost, InfernoSpawnPost);
	}
}

void InfernoSpawnPost(int entity)
{
	RequestFrame(NextFrame_InfernoSpawn, EntIndexToEntRef(entity));
}

void NextFrame_InfernoSpawn(any data)
{
	int entity = EntRefToEntIndex(data);
	if (entity != INVALID_ENT_REFERENCE)
	{
		CheckInfernoZeroDeltas(entity, 0, GetEntProp(entity, Prop_Send, "m_fireCount"));
		SDKHook(entity, SDKHook_Think, InfernoThink);
		SDKHook(entity, SDKHook_ThinkPost, InfernoThinkPost);
	}
}

int g_iFireCountPreThink;
Action InfernoThink(int entity)
{
	g_iFireCountPreThink = GetEntProp(entity, Prop_Send, "m_fireCount");
	return Plugin_Continue;
}

void InfernoThinkPost(int entity)
{
	int start = g_iFireCountPreThink;
	int end = GetEntProp(entity, Prop_Send, "m_fireCount");
	CheckInfernoZeroDeltas(entity, start, end);
}

void CheckInfernoZeroDeltas(int entity, int start, int end)
{
	for (int i = start; i < end; ++i)
	{
		if (GetEntProp(entity, Prop_Send, "m_fireXDelta", _, i) == 0
		 && GetEntProp(entity, Prop_Send, "m_fireYDelta", _, i) == 0)
		{
			switch (GetRandomInt(0, 3))
			{
				case 0: { SetEntProp(entity, Prop_Send, "m_fireXDelta", -1, _, i); }
				case 1: { SetEntProp(entity, Prop_Send, "m_fireXDelta", 1, _, i); }
				case 2: { SetEntProp(entity, Prop_Send, "m_fireYDelta", -1, _, i); }
				case 3: { SetEntProp(entity, Prop_Send, "m_fireYDelta", 1, _, i); }
			}
		}
	}
}