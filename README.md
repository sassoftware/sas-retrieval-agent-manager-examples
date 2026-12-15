# sas-retrieval-agent-manager-examples

## Overview

This repository contains code examples for using the APIs provided by SAS Retrieval Agent Manager (RAM).

> [!IMPORTANT]
> This repository is an open source project under the [Apache License 2.0](LICENSE). The software and documentation are provided on an **AS IS** basis, without warranties or conditions. SAS does not accept responsibility for use of this repository and does not provide support except where applicable law requires otherwise. See [SUPPORT.md](SUPPORT.md) for the support policy.

<!--
### What's New
If applicable to your project, list new features you want users to be aware of.
This section might supplement the Changelog file from the repository and only highlight important changes.
-->

### Examples

#### Web App

| Example | Description |
| ------ | ------ |
| [chat web app](/chat-webapp/) | This example demonstrates how to build a web-based chat interface to interact with SAS Retrieval Agent Manager. The application allows users to authenticate with their SAS RAM credentials, select from available document collections, and ask questions about private documents that have been added to SAS RAM Agent Manager. It provides a complete implementation of a Next.js-based chat application with authentication, session management, and real-time query capabilities. |

#### Agent Orchestrators

| Example | Description |
| ------ | ------ |
| [news orchestrator](/examples/agent_orchestrators/news_orchestrator/) | An advanced orchestrator that coordinates domain-specific news agents to produce cross-domain news analysis and insight-driven narratives. |
| [simple orchestrator](/examples/agent_orchestrators/simple_orchestrator/) | A minimal, no-code orchestrator example that demonstrates the basic sub-agent coordination pattern. |

#### Agents

| Example | Description |
| ------ | ------ |
| [agentstore notes agent](/examples/agents/agentstore_notes_agent/) | An agent that demonstrates using the `AgentStore` to summarize and persist conversation notes across turns. |
| [banking agent](/examples/agents/banking_agent/) | A banking climate-risk analysis agent that queries bank report collections, supports templated questions, compares bank groups, and can generate chart output. |
| [business news agent](/examples/agents/business_news_agent/) | A no-code agent specialized in business and financial news, with access to a news collection and search tools. |
| [default tool calling agent](/examples/agents/default_tool_calling_agent/) | A default RAM code agent template that uses experiment-configured tools, collections, and retrieval settings. |
| [doc metadata augmentation agent](/examples/agents/doc_metadata_augmentation_agent/) | An agent that demonstrates retrieval with metadata-aware prompting by injecting file name, page number, and chunk details into LLM context. |
| [financial agent](/examples/agents/financial_agent/) | An agent that combines structured financial data queries with unstructured document search to generate client-specific daily market updates. |
| [health news agent](/examples/agents/health_news_agent/) | A no-code agent specialized in health and medical news, with access to a news collection and search tools. |
| [image render agent](/examples/agents/image_render_agent/) | An agent that demonstrates how to render tool-generated images in the RAM chat using base64-encoded image output. |
| [mcp tool agent](/examples/agents/mcp_tool_agent/) | A code agent template that discovers and directly invokes MCP tools by name from user prompts, bypassing LLM-driven tool selection. |
| [metadata filtering](/examples/agents/metadata_filtering_agent/) | Examples showing how to narrow retrieval using custom metadata, either through explicit filters or Agentic Retrieval. |
| [multiple llms agent](/examples/agents/multiple_llms_agent/) | An agent that routes prompts between low- and high-reasoning LLM aliases to show dynamic multi-model selection in a single agent template. |
| [news information finder](/examples/agents/news_information_finder/) | A general-purpose news search agent with access to all news collections and web search tools. |
| [science and tech news agent](/examples/agents/science_tech_news_agent/) | A no-code agent specialized in science and technology news, with access to a news collection and search tools. |
| [street view agent](/examples/agents/street_view_agent/) | An agent that uses Street View MCP tools to analyze images, render previews, and answer follow-up questions. |
| [tool timeout configuration agent](/examples/agents/timeout_agent/) | A code agent template that configures tool and query timeout values through environment variables. |

#### Catalog MCP Servers

| Example | Description |
| ------ | ------ |
| [openapi mcp server](/examples/catalog_mcp_servers/openapi_mcp_server/) | RAM's built-in OpenAPI MCP Server catalog template, which auto-generates MCP tools from an OpenAPI spec with no custom code or container. Includes an [F1 Connect API](/examples/catalog_mcp_servers/openapi_mcp_server/f1_connect_mcp_server/) example. |
| [remote mcp server](/examples/catalog_mcp_servers/remote_mcp_server/) | RAM's built-in Remote MCP Server catalog template, which connects directly to an externally hosted MCP server over HTTP. Includes an [Exa web search](/examples/catalog_mcp_servers/remote_mcp_server/exa_web_search_mcp_server/) example. |

#### Code MCP Servers

| Example | Description |
| ------ | ------ |
| [finance tools](/examples/code_mcp_servers/finance_tools/) | An MCP server example that has finance and quantitative analysis tools, including market data lookup, regression, summary statistics, and arithmetic helpers. |
| [news search tools](/examples/code_mcp_servers/news_search_tools/) | An MCP server example that has web search tools for finding news from NYT, Reddit, DuckDuckGo, and Yahoo Finance. |
| [simple calculator](/examples/code_mcp_servers/simple_calculator/) | A minimal single-tool MCP server example that adds two integers. |
| [street view](/examples/code_mcp_servers/street_view/) | Google Street View imagery and road or path route distance tools. |
| [skills](/examples/code_mcp_servers/skills/) | A dynamic skill execution MCP server that loads markdown procedural skills on demand and exposes an `invoke_skill` tool. |
| [web search](/examples/code_mcp_servers/web_search/) | A lightweight web search MCP server example built on DuckDuckGo search via the `ddgs` package. |

#### Container MCP Servers

| Example | Description |
| ------ | ------ |
| [chart generator](/examples/container_mcp_servers/chart_generator/) | A container MCP server that generates charts and returns base64-encoded images for use in RAM agents. |
| [Postgres db connection template](/examples/container_mcp_servers/postgres_db_connection_template/) | A container MCP server template that uses Google GenAI Toolbox prebuilt Postgres tools for database connectivity. |
| [SAS Viya connection](/examples/container_mcp_servers/sas_mcp_server/) | A container MCP server template that uses sassoftware/sas-mcp-server tools for connectivity with SAS Viya. |
| [wikipedia](/examples/container_mcp_servers/wikipedia/) | A container MCP server template that uses the `docker.io/mcp/wikipedia-mcp` image to give RAM agents Wikipedia search and article tools. |

#### Custom Sources

| Example | Description |
| ------ | ------ |
| [file tags](/examples/custom_sources/file_tags/) | A custom source example that generates three IT support documents and tags them by source filename, including multiple tags on one file. |
| [financial news fetcher](/examples/custom_sources/financial_news_fetcher/) | A custom source example that fetches technology-sector financial news, generates a PDF digest, and saves the PDF into a RAM source for downstream collection ingestion. |
| [gemma image captioning](/examples/custom_sources/gemma_image_captioning/) | A custom source example that sends uploaded structural diagram PNG images to a Gemma vision model and saves the JSON captions into the RAM source for collection ingestion. |
| [news source](/examples/custom_sources/news_source/) | A parameterized news source that fetches from NYT, Reddit, and Yahoo Finance for a configurable news domain. |
| [NYT front page source](/examples/custom_sources/nyt_front_page_source/) | A custom soure example that fetches the daily headlines from all 26 NYT Top Stories sections. |
| [SharePoint documents](/examples/custom_sources/sharepoint/) | A custom source example that uses Microsoft Graph to download all files from the default document library of a SharePoint site, and keeps the folder structure. |
| [structured output](/examples/custom_sources/structured_output/) | A custom source example that uses structured LLM output to generate synthetic medical records, and saves the records as CSV files for ingestion. |

### Scripts

| Script | Description |
| ------ | ----------- |
| [A2A endpoint exposure](/scripts/a2a-expose/) | Bash and PowerShell scripts that expose a RAM agent as a public Agent-to-Agent (A2A) endpoint through a Contour HTTPProxy route or an NGINX Ingress, without the RAM UI extension. |

### Helm Charts

| Chart | Description |
| ------ | ----------- |
| [litellm](/helm-charts/litellm/) | Deploys the LiteLLM proxy with pluggable routing (Ingress, Gateway API, Contour, OpenShift), config-file or database-backed model management, an optional Valkey response cache, and optional Langfuse tracing. |
| [model serving](/helm-charts/model-serving/) | Installs KServe from locked upstream Helm dependencies and supports values-driven InferenceService and LLMInferenceService deployments. |
| [semantic router](/helm-charts/semantic-router/) | Runs the vLLM Semantic Router behind Envoy as an `ext_proc` filter. The router classifies prompts and selects a model before the request gets to LiteLLM, with optional jailbreak and PII guards. |

## Contributing

Maintainers are accepting patches and contributions to this project.
Please read [CONTRIBUTING.md](CONTRIBUTING.md) for details about submitting contributions to this project.

## License

Except for the the contents of the `/assets/images/` folder, this project is licensed under the [Apache 2.0 License](LICENSE). Elements in the `/assets/images/` folder are owned by SAS and are not released under an open source license. SAS and all other SAS Institute Inc. product or service names are registered trademarks or trademarks of SAS Institute Inc. in the USA and other countries. ® indicates USA registration.

## Additional Resources

[SAS Retrieval Agent Manager Help Center](https://go.documentation.sas.com/doc/en/ragntmgrcdc/default/ragntmgrug/titlepage.htm)
