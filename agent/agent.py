"""Minimal LangGraph agent for the lab.

The whole "agent" is the loop at the bottom of build_graph():

    model -> (wants a tool?) -> tools -> model -> ... -> final answer

The model is reached through the LiteLLM gateway with the agent's own virtual
key, so the platform sees every call: identity, budget, rate limit, audit trail.

Usage (inside the pod):
    python agent.py "How many pods are running in the ai-gateway namespace?"
"""

import os
import sys

from kubernetes import client, config
from langchain_core.messages import HumanMessage, SystemMessage
from langchain_core.tools import tool
from langchain_openai import ChatOpenAI
from langgraph.graph import START, MessagesState, StateGraph
from langgraph.prebuilt import ToolNode, tools_condition

SYSTEM_PROMPT = (
    "You are a read-only Kubernetes assistant. "
    "Use the tools to look at the cluster before answering; never guess. "
    "Answer briefly, in plain English."
)


def _core_v1() -> client.CoreV1Api:
    """In-cluster credentials = the pod's ServiceAccount token (no static keys)."""
    try:
        config.load_incluster_config()
    except config.ConfigException:
        config.load_kube_config()  # lets you run the script from your laptop too
    return client.CoreV1Api()


@tool
def list_pods(namespace: str) -> str:
    """List the pods in one Kubernetes namespace with their phase and restart count.

    Args:
        namespace: the namespace name, e.g. "ai-gateway".
    """
    try:
        pods = _core_v1().list_namespaced_pod(namespace=namespace, limit=50).items
    except client.ApiException as exc:
        return f"Kubernetes API error {exc.status}: {exc.reason}"
    if not pods:
        return f"No pods found in namespace {namespace}."
    lines = []
    for pod in pods:
        restarts = sum(cs.restart_count for cs in (pod.status.container_statuses or []))
        lines.append(f"{pod.metadata.name}: phase={pod.status.phase}, restarts={restarts}")
    return "\n".join(lines)


@tool
def count_pods_by_phase() -> str:
    """Count pods across the whole cluster, grouped by namespace and phase."""
    try:
        pods = _core_v1().list_pod_for_all_namespaces(limit=500).items
    except client.ApiException as exc:
        return f"Kubernetes API error {exc.status}: {exc.reason}"
    counts: dict[tuple[str, str], int] = {}
    for pod in pods:
        key = (pod.metadata.namespace, pod.status.phase)
        counts[key] = counts.get(key, 0) + 1
    return "\n".join(f"{ns}: {n} {phase}" for (ns, phase), n in sorted(counts.items()))


TOOLS = [list_pods, count_pods_by_phase]


def build_graph():
    llm = ChatOpenAI(
        base_url=os.environ["LITELLM_BASE_URL"],   # the gateway, not a model server
        api_key=os.environ["LITELLM_API_KEY"],     # the agent's virtual key
        model=os.environ.get("LITELLM_MODEL", "local-small"),
        temperature=0,
        timeout=180,
    ).bind_tools(TOOLS)

    def call_model(state: MessagesState):
        return {"messages": [llm.invoke(state["messages"])]}

    builder = StateGraph(MessagesState)
    builder.add_node("model", call_model)
    builder.add_node("tools", ToolNode(TOOLS))
    builder.add_edge(START, "model")
    # tools_condition routes to "tools" if the model asked for one, otherwise ends
    builder.add_conditional_edges("model", tools_condition)
    builder.add_edge("tools", "model")
    return builder.compile()


def main() -> int:
    question = " ".join(sys.argv[1:]).strip()
    if not question:
        print('usage: python agent.py "<question about the cluster>"', file=sys.stderr)
        return 2

    graph = build_graph()
    state = {"messages": [SystemMessage(SYSTEM_PROMPT), HumanMessage(question)]}

    # recursion_limit caps the loop: a confused model cannot burn budget forever
    final = None
    for step in graph.stream(state, {"recursion_limit": 8}, stream_mode="values"):
        final = step["messages"][-1]
        calls = getattr(final, "tool_calls", None)
        if calls:
            for call in calls:
                print(f"[tool call] {call['name']}({call['args']})", file=sys.stderr)
        elif final.type == "tool":
            print(f"[tool result] {str(final.content)[:200]}", file=sys.stderr)

    print(final.content if final else "(no answer)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
