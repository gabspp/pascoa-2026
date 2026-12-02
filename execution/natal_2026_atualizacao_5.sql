-- Natal 2026 — atualização 5 (02/12)
--  1. Pão de mel de damasco a R$ 12 (avulso e dentro das caixas)
--  2. Retirada todos os dias até 30/12, menos 25 e 28 (inclui as segundas 7, 14 e 21).
--     Dia 31 fechado (sem retirada e sem entrega).
--  3. Validade e conservação das sobremesas (3 dias, na geladeira) e FAQs
BEGIN;

-- 1. Damasco
UPDATE produtos SET preco = 12
WHERE campanha = 'natal-2026' AND nome = 'Pão de mel damasco';

-- 2. Datas
-- Segundas 7, 14 e 21: só retirada (entrega continua de terça a sábado)
INSERT INTO datas_disponiveis (data, ativo, permite_retirada, permite_entrega, horario)
VALUES ('2026-12-07', TRUE, TRUE, FALSE, NULL),
       ('2026-12-14', TRUE, TRUE, FALSE, NULL),
       ('2026-12-21', TRUE, TRUE, FALSE, NULL)
ON CONFLICT (data) DO UPDATE SET ativo = TRUE, permite_retirada = TRUE;

-- 25, 28 e 31: loja fechada, sem retirada nem entrega
UPDATE datas_disponiveis SET ativo = FALSE WHERE data IN ('2026-12-25', '2026-12-28', '2026-12-31');

-- 3. Sobremesas: validade e conservação (aparece no card e na janela do produto)
UPDATE produtos
SET config = COALESCE(config, '{}'::jsonb) || '{"conservacao":"Validade de 3 dias, sempre na geladeira"}'::jsonb
WHERE campanha = 'natal-2026' AND categoria_slug = 'sobremesas-natal';

-- FAQs
UPDATE faqs SET resposta = 'Na nossa loja do Catete: Rua Arthur Bernardes, 26, loja B. Retiradas todos os dias até 30 de dezembro, menos nos dias 25 e 28, quando a loja fica fechada. No dia 24, até as 12h.'
WHERE campanha = 'natal-2026' AND pergunta = 'Onde faço a retirada?';

UPDATE faqs SET pergunta = 'Qual a validade dos produtos?',
  resposta = 'Pães de mel: 12 dias a partir da fabricação (doce de leite com nozes, caramelo salgado, Cajutella, damasco e sem recheio). Maracujá e laranja: 7 dias. Sobremesas de Natal: 3 dias, sempre na geladeira.'
WHERE campanha = 'natal-2026' AND pergunta IN ('Qual a validade dos pães de mel?', 'Qual a validade dos produtos?');

UPDATE faqs SET resposta = 'Você escolhe o tamanho (3, 6, 9 ou 15 pães de mel) e os sabores. O preço é R$ 5 da caixa mais R$ 11 por pão de mel (o de damasco é R$ 12).'
WHERE campanha = 'natal-2026' AND pergunta = 'Como funciona a caixinha para presente?';

UPDATE faqs SET resposta = 'Sim, na cidade do Rio de Janeiro, de terça a sábado, até 30 de dezembro (inclusive no dia 24). O valor do frete depende do bairro e aparece no pedido.'
WHERE campanha = 'natal-2026' AND pergunta = 'Vocês entregam?';

COMMIT;
