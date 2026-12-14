# Grafana 관제 VM. Compose는 custom_data.tf → cloud-init 이 첫 부팅에 올린다.
# 사설 IP는 고정하지 않는다. apply 때 Azure가 준 주소를 output.private_cidr 로 넘긴다.
# destroy 후 다시 apply 하면 주소가 바뀔 수 있다. prevent_destroy 없음.
# SSH는 앱 VM과 같이 노트북 /32 → 22, 같은 공개키.

locals {
  tags = { project = "petclinic", environment = "azure_dr", component = "monitoring" } # Azure 포털에서 이 VM을 관제용으로 구분하는 태그
}

resource "azurerm_public_ip" "this" {           # 노트북 SSH용 공인 IP. Standard SKU는 Static만 가능
  name                = "Pet-DR-grafana"        # Azure 리소스 이름
  resource_group_name = var.resource_group_name # 기존 DR 리소스 그룹에 넣음
  location            = var.location            # RG와 같은 지역 (Korea Central)
  allocation_method   = "Static"                # 재부팅해도 공인 IP가 안 바뀜. 사설 IP 고정과는 별개
  sku                 = "Standard"              # Basic은 곧 종료. 가용영역·NSG와 맞춤
  zones               = [var.zone]              # VM과 같은 가용영역
  tags                = local.tags
}

resource "azurerm_network_security_group" "this" { # NIC(ENI)에 붙일 방화벽(Security Group). 서브넷 NSG가 아님
  name                = "Pet-DR-grafana-nsg"
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = local.tags

  security_rule {
    name                       = "ssh-from-laptop" # 규칙 표시 이름
    priority                   = 100               # 작을수록 먼저. 100~4096
    direction                  = "Inbound"         # 밖에서 VM으로 들어오는 트래픽
    access                     = "Allow"           # 이 조건이면 통과
    protocol                   = "Tcp"             # SSH는 TCP
    source_port_range          = "*"               # 노트북 출발 포트는 임의
    destination_port_range     = "22"              # VM이 받는 SSH 포트
    source_address_prefix      = "${var.my_ip}/32" # 노트북 공인 IP 한 대만
    destination_address_prefix = "*"               # 이 NIC로 들어오는 목적지 전부
  }

  security_rule {
    name                       = "grafana-from-laptop" # 브라우저로 Grafana UI
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3000" # Grafana UI. 9090·3100은 NSG에서 안 염
    source_address_prefix      = "${var.my_ip}/32"
    destination_address_prefix = "*"
  }

  # SSH 규칙과 기존 팀원 접속은 그대로 두고 웹 화면만 한 주소에 추가로 허용한다.
  dynamic "security_rule" {
    for_each = var.viewer_ip == "" ? [] : [var.viewer_ip]
    content {
      name                       = "grafana-from-junseok"
      priority                   = 120
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "3000"
      source_address_prefix      = "${security_rule.value}/32"
      destination_address_prefix = "*"
    }
  }

  # 임시 공개를 해제할 때 기존 웹 허용 목록과 SSH 규칙을 그대로 유지한다.
  dynamic "security_rule" {
    for_each = var.public_web_access ? [1] : []
    content {
      name                       = "grafana-temporary-public"
      priority                   = 130
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "3000"
      source_address_prefix      = "0.0.0.0/0"
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_network_interface" "this" { # VM의 가상 랜카드. 사설 IP는 여기가 받음
  name                = "Pet-DR-grafana-nic"
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = local.tags

  ip_configuration {
    name                          = "primary"                 # NIC 안 IP 설정 이름
    subnet_id                     = var.subnet_id             # Pet-DR-private-1
    private_ip_address_allocation = "Dynamic"                 # 주소를 코드에 안 씀. Azure가 서브넷에서 할당
    public_ip_address_id          = azurerm_public_ip.this.id # 이 NIC에 공인 IP 연결 → SSH 가능
  }
}

resource "azurerm_network_interface_security_group_association" "this" { # NIC ↔ NSG 연결
  network_interface_id      = azurerm_network_interface.this.id          # 위 NIC
  network_security_group_id = azurerm_network_security_group.this.id     # 위 SSH NSG
}

resource "azurerm_linux_virtual_machine" "this" { # Grafana를 올릴 Ubuntu VM
  name                = "Pet-DR-grafana"          # Azure VM 이름 · 호스트네임
  resource_group_name = var.resource_group_name
  location            = var.location
  zone                = var.zone           # 가용영역. 공인 IP zones와 같아야 함
  size                = "Standard_B2s"     # 2 vCPU / 4GiB. Compose용 최소선
  admin_username      = var.admin_username # SSH 로그인 계정. 기본 azureuser
  tags                = local.tags

  network_interface_ids = [
    azurerm_network_interface.this.id, # 이 VM이 쓰는 NIC (사설+공인)
  ]

  # Azure custom_data로 cloud-init 설정을 전달한다. Azure user_data와는 별개 속성이며 여기서는 사용하지 않는다.
  custom_data = base64encode(local.cloudinit) # AzureRM provider는 이 값 변경을 VM 교체로 처리한다.

  # 첫 부팅 스크립트의 줄바꿈·내용 차이만으로 운영 Grafana와 디스크를 교체하지 않는다.
  # 새 VM을 만들 때는 위 스크립트를 사용하지만, 기존 VM의 설정 갱신은 담당자가 별도로 진행해야 한다.
  # 크기·디스크·네트워크 등 다른 속성은 계속 plan에서 비교한다.
  lifecycle {
    ignore_changes = [custom_data]
  }

  identity {
    type = "SystemAssigned" # Grafana 컨테이너가 IMDS 로 Azure Monitor·LAW 를 읽음. 앱 등록 비밀 없음
  }

  disable_password_authentication = true # 비밀번호 로그인 끔. 키만

  admin_ssh_key {
    username   = var.admin_username # authorized_keys 주인. admin_username과 같아야 함
    public_key = var.ssh_public_key # DR-DB-key.pem 짝 공개키. 노트북 ~/.ssh에 비밀키
  }

  os_disk {
    name                 = "Pet-DR-grafana-os" # 부팅 디스크 이름
    caching              = "ReadWrite"         # OS 디스크 기본 캐시
    storage_account_type = "Standard_LRS"      # HDD급 로컬 중복. 연습용 저비용
  }

  source_image_reference {
    publisher = "Canonical"        # Ubuntu 만든 곳
    offer     = "ubuntu-24_04-lts" # 24.04 LTS 마켓플레이스 오퍼
    sku       = "server"           # 서버 이미지 (데스크톱 아님)
    version   = "latest"           # apply 시점의 최신 패치 이미지
  }
}
