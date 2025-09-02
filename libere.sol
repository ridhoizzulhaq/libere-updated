// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// OpenZeppelin v5.x
import "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/common/ERC2981.sol";
import "@openzeppelin/contracts/token/ERC1155/IERC1155Receiver.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/introspection/IERC165.sol";

contract Libere is
    ERC1155,
    Ownable,
    ERC2981,
    IERC1155Receiver,
    ReentrancyGuard
{
    event ItemCreated(
        uint256 indexed id,
        uint256 price,
        address indexed recipient,
        address indexed creator,
        uint96 royalty,
        string metadataUri
    );
    event ItemPurchased(address indexed buyer, uint256 indexed id, uint256 amount);
    event ItemPurchasedForLibrary(address indexed buyer, uint256 indexed id, uint256 amount);
    event Withdrawal(address indexed recipient, uint256 amount);
    event NFTRented(address indexed user, uint256 indexed tokenId, uint256 accessEndTime);

    struct Item {
        uint256 id;
        uint256 price;
        address payable recipient;
        uint256 balance;
    }

    struct AccessInfo {
        uint256 tokenId;
        uint256 accessEndTime;
    }

    mapping(uint256 => Item) public items;
    mapping(uint256 => string) private tokenURIs;
    mapping(address => AccessInfo) public accessRegistry;
    mapping(uint256 => uint256) public accessCount;


    constructor() ERC1155("Libere") Ownable(msg.sender) {}

    // ===== Create Item (permissionless) =====
    function createItem(
        uint256 id,
        uint256 price,
        address payable recipient,
        address royaltyRecipient,
        uint96 royaltyValue,
        string memory metadataUri
    ) public {
        require(recipient != address(0), "Invalid recipient address");
        require(royaltyRecipient != address(0), "Invalid royalty recipient");
        require(price > 0, "Price must be greater than zero");
        require(royaltyValue <= 1000, "Royalty too high"); // 10%
        require(items[id].recipient == address(0), "Item already exists");

        items[id] = Item({ id: id, price: price, recipient: recipient, balance: 0 });
        tokenURIs[id] = metadataUri;

        _setTokenRoyalty(id, royaltyRecipient, royaltyValue);

        emit ItemCreated(id, price, recipient, msg.sender, royaltyValue, metadataUri);
    }

    // ===== Primary Sales =====
    function purchaseItem(uint256 id, uint256 amount) public payable {
        Item storage item = items[id];
        require(item.price > 0, "Item does not exist");
        require(msg.value == item.price * amount, "Incorrect Ether value");

        _mint(msg.sender, id, amount, "");
        item.balance += msg.value;

        emit ItemPurchased(msg.sender, id, amount);
    }

    function purchaseItemForLibrary(uint256 id, uint256 amount) public payable {
        Item storage item = items[id];
        require(item.price > 0, "Item does not exist");
        require(msg.value == item.price * amount, "Incorrect Ether value");

        _mint(address(this), id, amount, "");
        item.balance += msg.value;

        emit ItemPurchasedForLibrary(msg.sender, id, amount);
    }

    // ===== Withdraw (reentrancy-safe) =====
    function withdrawFunds(uint256 id) public nonReentrant {
        Item storage item = items[id];
        require(msg.sender == item.recipient, "Only the recipient can withdraw");
        uint256 amount = item.balance;
        require(amount > 0, "No funds available for withdrawal");

        item.balance = 0;
        (bool ok, ) = item.recipient.call{value: amount}("");
        require(ok, "Withdrawal failed");

        emit Withdrawal(item.recipient, amount);
    }

    // ===== Rental (3 days) =====
    function rentAccess(uint256 id) public {
        require(balanceOf(address(this), id) > 0, "Library does not hold this NFT");

        AccessInfo storage info = accessRegistry[msg.sender];

        if (info.tokenId == id && info.accessEndTime <= block.timestamp) {
            if (accessCount[id] > 0) {
                unchecked { accessCount[id] -= 1; }
            }
            info.tokenId = 0;
            info.accessEndTime = 0;
        }

        require(info.accessEndTime < block.timestamp, "Previous access still valid");
        require(accessCount[id] < balanceOf(address(this), id), "No more access available");

        info.tokenId = id;
        info.accessEndTime = block.timestamp + 3 days;
        accessCount[id] += 1;

        emit NFTRented(msg.sender, id, info.accessEndTime);
    }

    function cleanExpiredAccess(address user) public {
        AccessInfo storage info = accessRegistry[user];
        if (info.accessEndTime > 0 && info.accessEndTime <= block.timestamp) {
            uint256 id = info.tokenId;
            info.tokenId = 0;
            info.accessEndTime = 0;
            if (id != 0 && accessCount[id] > 0) {
                unchecked { accessCount[id] -= 1; }
            }
        }
    }

    function hasAccess(address user, uint256 id) public view returns (bool) {
        AccessInfo memory info = accessRegistry[user];
        return info.tokenId == id && info.accessEndTime > block.timestamp;
    }

    function getAccessInfo(uint256 id) public view returns (uint256 availableNFTs, uint256 accessedNFTs) {
        availableNFTs = balanceOf(address(this), id);
        accessedNFTs = accessCount[id];
        return (availableNFTs, accessedNFTs);
    }

    // ===== Metadata =====
    function uri(uint256 id) public view override returns (string memory) {
        return tokenURIs[id];
    }

    function setURI(uint256 id, string memory newuri) public onlyOwner {
        require(items[id].recipient != address(0), "Item does not exist");
        tokenURIs[id] = newuri;
    }

    function checkBalance(uint256 id) public view returns (uint256) {
        return items[id].balance;
    }

    // ===== IERC1155Receiver =====
    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes calldata
    ) external pure override returns (bytes4) {
        return this.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(
        address,
        address,
        uint256[] calldata,
        uint256[] calldata,
        bytes calldata
    ) external pure override returns (bytes4) {
        return this.onERC1155BatchReceived.selector;
    }

    // ===== ERC165 / supportsInterface =====
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(ERC1155, ERC2981, IERC165)
        returns (bool)
    {
        return
            interfaceId == type(IERC1155Receiver).interfaceId ||
            super.supportsInterface(interfaceId);
    }

    // Reject stray ETH
    receive() external payable { revert(); }
    fallback() external payable { revert(); }
}
