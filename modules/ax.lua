-- 入力の途中で行う AX の問い合わせに上限を付ける。クリックやキー入力を長く待たせないため。
-- 上限は要素ごとの設定で、取得した子要素には引き継がれない。問い合わせる要素は必ずここを通して作る。
local M = {}

local TIMEOUT_SECONDS = 0.05

-- 上限を付けた要素を返す。要素がない・上限を設定できないときは nil。
function M.bounded(element)
  if element then return element:setTimeout(TIMEOUT_SECONDS) end
end

function M.application(app)
  return M.bounded(hs.axuielement.applicationElement(app))
end

-- 属性の値が要素のとき、上限を付けて返す。取得に失敗したら nil と理由。
function M.child(element, attribute)
  local child, err = element:attributeValue(attribute)
  if not child then return nil, err end
  return M.bounded(child)
end

return M
