---
stepsCompleted: [1, 2, 3, 4, 5, 6, 7, 8]
inputDocuments: []
workflowType: 'architecture'
project_name: 'test-nuva'
user_name: 'Francisco'
date: '2026-03-04'
---

# Architecture Decision Document
## Sistema de Resolución Automática de Tickets

---

## Contexto

Plataforma de ecommerce con aproximadamente **2 millones de tickets mensuales** gestionados en Zendesk. El objetivo es resolver automáticamente al menos el **60% de los tickets** mediante un sistema de IA, aliviando la carga del equipo de soporte sin reemplazar Zendesk ni el flujo operativo existente.

---

## Constraints

- **Sin alucinaciones**: las respuestas deben estar 100% basadas en datos reales. Nunca se inventa información.
- **24/7**: el sistema debe estar siempre operativo. Si la IA falla, los tickets escalan a humanos automáticamente — nunca se pierden.
- **Multilingüe**: respuestas en español, francés o inglés según el idioma del ticket.
- **Control humano**: los operadores pueden interrumpir y tomar el control de cualquier conversación en cualquier momento.
- **No reemplaza Zendesk**: se integra como capa de automatización sobre el sistema existente.

---

## Solución General

Sistema proactivo que intercepta cada ticket nuevo vía webhook de Zendesk, intenta resolverlo automáticamente mediante un pipeline de dos agentes de IA, y escala al equipo humano cuando no puede garantizar una respuesta válida.

El procesamiento es **asíncrono**: el webhook responde inmediatamente y los tickets se encolan para ser procesados por workers en paralelo. Esto permite absorber picos de tráfico sin degradar el sistema.

---

## Fuentes de Datos

| Fuente | Uso |
|--------|-----|
| DB de producción (solo lectura) | Datos reales de usuarios, pedidos, devoluciones |
| Knowledge Base (ES / FR / EN) | FAQs, políticas de devolución, lógica de negocio |
| Historial de tickets resueltos | Fuente secundaria para mejorar con el tiempo |

---

## Pipeline de Resolución

### Agente Resolver
Responsabilidad única: **buscar datos reales**. Consulta la DB y la knowledge base. No redacta ni interpreta — devuelve los datos crudos encontrados, o vacío si no encuentra información suficiente.

### Agente Validador
Responsabilidad única: **redactar, validar y decidir**. Toma los datos crudos del Resolver, redacta la respuesta en el idioma correcto con el tono adecuado, y determina si es apta para enviar al cliente. Si no es apta o los datos estaban vacíos → escala.

Esta separación concentra el riesgo de alucinación en un único punto controlado (el Validador) y hace que el Resolver sea casi determinístico.

---

## Escalabilidad

| Métrica | Valor |
|---------|-------|
| Volumen promedio | ~46 tickets/minuto |
| Picos estimados | ~150-230 tickets/minuto (3-5x promedio) |
| Modelo de procesamiento | Asíncrono con queue y workers en paralelo |

- La queue soporta **priorización** de tickets según urgencia
- El LLM provider tiene **rate limiting con backoff** para evitar saturación
- Si el sistema de IA falla completamente, todos los tickets escalan a humanos automáticamente

---

## Handoff a Humanos

Cuando un ticket escala, el agente humano recibe en Zendesk:
- El ticket original
- Un resumen del contexto trabajado por la IA
- La razón del escalado

El operador puede también **interrumpir en cualquier momento** una conversación activa — el sistema se detiene inmediatamente y cede el control.

---

## Diagrama de Arquitectura

```mermaid
flowchart TD
    ZD[Zendesk\nTicket nuevo] -->|Webhook| API[API Gateway\nRecepción]
    API -->|200 OK inmediato| ZD
    API --> Q[Queue de tickets\ncon prioridad]

    Q --> W[Orquestador]

    W --> CLS[Clasificador\n¿Puedo resolverlo?]
    CLS -->|No| ESC[Escalado a humano]

    CLS -->|Sí| LANG[Detector de idioma]
    LANG --> RES[Agente Resolver\nBusca datos reales]

    RES -->|Consulta| DB[(DB Producción\nsolo lectura)]
    RES -->|Consulta| KB[(Knowledge Base\nES / FR / EN)]

    RES -->|Datos crudos\no vacío| VAL[Agente Validador\nRedacta · Adapta tono e idioma · Valida]

    VAL -->|Apta| RESP[Respuesta en Zendesk]
    VAL -->|No apta o datos vacíos| ESC

    RESP --> ZD2[Zendesk\nTicket resuelto]
    ESC --> ZD3[Zendesk\nAsignado a agente]
    ZD3 --> HUM[Agente humano\n+ resumen de contexto]

    LLM[LLM Provider\ncon rate limiting] --> VAL

    style ESC fill:#f96,color:#000
    style RESP fill:#6f6,color:#000
    style HUM fill:#69f,color:#000
    style RES fill:#ff9,color:#000
    style VAL fill:#ff9,color:#000
```

---

## Decisiones Clave y Razones

| Decisión | Elección | Razón |
|----------|----------|-------|
| Integración Zendesk | Webhook + API propia | No reemplaza Zendesk, se integra sobre él |
| Procesamiento | Asíncrono con queue | 2M tickets/mes requiere desacoplar recepción de procesamiento |
| Anti-alucinación | Resolver determinístico + Validador con scoring | Concentra el riesgo en un punto controlado |
| Arquitectura de agentes | Multi-agente con separación de responsabilidades | Resolver busca, Validador redacta y decide — responsabilidad única por agente |
| Multilingüe | Detección automática + respuesta en idioma del ticket | Requisito de negocio, manejado por el Validador |
| Fallback | Escalado automático a humanos si IA falla | Garantiza 24/7 sin pérdida de tickets |
```
